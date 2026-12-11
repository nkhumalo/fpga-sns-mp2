// rtl/mo_bram.v
// 256 x 16-bit Synchronous Block RAM (infers Lattice SB_RAM40_4K EBR)
`default_nettype none

module mo_bram (
    input  wire               clk,
    input  wire               wen,
    input  wire        [7:0]  addr,  // 8-bit address: 0..255 (holds 140 occ + 56 vir = 196 words)
    input  wire signed [15:0] wdata,
    output reg  signed [15:0] rdata
);

    reg signed [15:0] mem [0:255];

    always @(posedge clk) begin
        if (wen) begin
            mem[addr] <= wdata;
        end
        rdata <= mem[addr]; // 1-cycle synchronous read latency (matches spram_bank!)
    end

endmodule
`default_nettype wire
