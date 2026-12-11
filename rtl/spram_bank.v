// rtl/spram_bank.v
// 64 KB (32,768 x 16-bit) SRAM Bank built from two Lattice SB_SPRAM256KA blocks
`default_nettype none

module spram_bank (
    input  wire               clk,
    input  wire               wen,   // 1 = Write wdata to addr, 0 = Read from addr
    input  wire        [14:0] addr,  // 15-bit address: 0 to 32,767
    input  wire signed [15:0] wdata, // 16-bit data to write
    output wire signed [15:0] rdata  // 16-bit data read out (1-cycle synchronous latency)
);

    wire [15:0] rdata_lo;
    wire [15:0] rdata_hi;

    // Register addr[14] by 1 clock cycle so the output MUX matches SPRAM's 1-cycle read latency!
    reg bank_sel_q = 1'b0;
    always @(posedge clk) begin
        bank_sel_q <= addr[14];
    end

    // Write only to the half selected by addr[14]
    wire wen_lo = wen & ~addr[14];
    wire wen_hi = wen &  addr[14];

    // Lower 32 KB (Addresses 0 .. 16,383)
    SB_SPRAM256KA spram_lo (
        .ADDRESS(addr[13:0]),
        .DATAIN(wdata),
        .MASKWREN(4'b1111),     // Enable writing all 4 nibbles (all 16 bits)
        .WREN(wen_lo),
        .CHIPSELECT(1'b1),
        .CLOCK(clk),
        .STANDBY(1'b0),
        .SLEEP(1'b0),
        .POWEROFF(1'b1),        // Active-low in Lattice silicon! 1'b1 = Power ON!
        .DATAOUT(rdata_lo)
    );

    // Upper 32 KB (Addresses 16,384 .. 32,767)
    SB_SPRAM256KA spram_hi (
        .ADDRESS(addr[13:0]),
        .DATAIN(wdata),
        .MASKWREN(4'b1111),
        .WREN(wen_hi),
        .CHIPSELECT(1'b1),
        .CLOCK(clk),
        .STANDBY(1'b0),
        .SLEEP(1'b0),
        .POWEROFF(1'b1),        // 1'b1 = Power ON!
        .DATAOUT(rdata_hi)
    );

    // Select read output based on which half was addressed 1 cycle ago
    assign rdata = bank_sel_q ? rdata_hi : rdata_lo;

endmodule
`default_nettype wire
