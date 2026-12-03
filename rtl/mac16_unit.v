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
    input  wire signed [31:0] acc_raw,   // raw 32-bit accumulator
    output wire signed [15:0] quant_out  // shifted int16 ready for SRAM       
);

wire [15:0] mac_out_hi; // upper 16 wires
wire [15:0] mac_out_lo; // lower 16 wires
assign acc_raw = {mac_out_hi, mac_out_lo}; // concatenation of high and low wires

