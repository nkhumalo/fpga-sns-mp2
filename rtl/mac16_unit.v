// Hardware 16x16 -> 32-bit Signed Multiply-Accumulate + Barrel Right-Shifter
`default_nettype none

module mac16_unit (
    input  wire               clk,
    input  wire               rst,
    input  wire               clear_acc, // 1 clock cycle to reset flip flops and accumulator
    input  wire               valid_in,  // valid a_in and b_in pair arrives
    input  wire signed [15:0] a_in,      // tensor_int16 from SPRAM
    input  wire signed [15:0] b_in,      // mo_int from Block RAM
    input  wire        [4:0]  shift_amt, // 5 wires ot hold number up to 32 that we need to shift prior to going 32 bit accum -> 16 bit SPRAM
    output wire signed [31:0] acc_raw,   // raw 32-bit accumulator
    output wire signed [15:0] quant_out  // shifted int16 ready for SRAM       
);

wire [15:0] mac_out_hi; // upper 16 wires
wire [15:0] mac_out_lo; // lower 16 wires
assign acc_raw = {mac_out_hi, mac_out_lo}; // concatenation of high and low wires

// Lattice iCE40UP5K DSP Primitive (16x16 Signed -> 32-bit Accumulator)
SB_MAC16 #(
    .NEG_TRIGGER(1'b0), 
    .C_REG(1'b0),
    .A_REG(1'b0),                    // Combinational inputs, registered 32-bit output
    .B_REG(1'b0),
    .D_REG(1'b0),
    .TOP_8x8_MULT_REG(1'b0),
    .BOT_8x8_MULT_REG(1'b0),
    .PIPELINE_16x16_MULT_REG1(1'b0),
    .PIPELINE_16x16_MULT_REG2(1'b0),
    .TOPOUTPUT_SELECT(2'b01),       // 01 = 16-bit accumulator upper half
    .TOPADDSUB_LOWERINPUT(2'b10),   // 10 = Multiplier upper 16 bits
    .TOPADDSUB_UPPERINPUT(1'b0),    // 0  = Feedback from upper accumulator
    .TOPADDSUB_CARRYSELECT(2'b10),  // 10 = Carry-in cascaded from lower 16-bit adder
    .BOTOUTPUT_SELECT(2'b01),       // 01 = 16-bit accumulator lower half
    .BOTADDSUB_LOWERINPUT(2'b10),   // 10 = Multiplier lower 16 bits
    .BOTADDSUB_UPPERINPUT(1'b0),    // 0  = Feedback from lower accumulator
    .BOTADDSUB_CARRYSELECT(2'b00),  // 00 = Constant 0 carry-in
    .MODE_8x8(1'b0),                 // 0  = Full 16x16 multiplier mode
    .A_SIGNED(1'b1),                 // 1  = Signed two's complement Port A
    .B_SIGNED(1'b1)                  // 1  = Signed two's complement Port B
) dsp_mac (
    .CLK(clk),
    .CE(valid_in | clear_acc),       // Enable clock on either clear or MAC step
    .C(16'd0),                       // Zero loaded into upper 16 bits on clear_acc
    .A(a_in),
    .B(b_in),
    .D(16'd0),                       // Zero loaded into lower 16 bits on clear_acc
    .AHOLD(1'b0),
    .BHOLD(1'b0),
    .CHOLD(1'b0),
    .DHOLD(1'b0),
    .IRSTTOP(rst),
    .IRSTBOT(rst),
    .ORSTTOP(rst),
    .ORSTBOT(rst),
    .OLOADTOP(clear_acc),            // Synchronously loads C (0) when clear_acc=1
    .OLOADBOT(clear_acc),            // Synchronously loads D (0) when clear_acc=1
    .ADDSUBTOP(1'b0),                // 0 = Add (accumulate)
    .ADDSUBBOT(1'b0),
    .OHOLDTOP(1'b0),
    .OHOLDBOT(1'b0),
    .CI(1'b0),
    .ACCUMCI(1'b0),
    .SIGNEXTIN(1'b0),
    .O({mac_out_hi, mac_out_lo}),
    .CO(),
    .ACCUMCO(),
    .SIGNEXTOUT()
);

wire signed [31:0] shifted = acc_raw >>> shift_amt;

// Fast Two's Complement overflow check: valid int16 has bits [31:15] all 0s or all 1s
wire pos_ovf = ~shifted[31] & (|shifted[30:15]);
wire neg_ovf =  shifted[31] & (~&shifted[30:15]);

assign quant_out = pos_ovf ?  16'sd32767 :
                   neg_ovf ? -16'sd32768 :
                              shifted[15:0];

endmodule
`default_nettype wire

// Saturation clamp into signed int16 [-32768, +32767]
//assign quant_out = (shifted >  32'sd32767) ?  16'sd32767 :
//                  (shifted < -32'sd32768) ? -16'sd32768 :
//                   shifted[15:0];
//
//endmodule
//`default_nettype wire