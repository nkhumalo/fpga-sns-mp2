// rtl/spram_pingpong.v
// Asymmetric 3+1 Ping-Pong SRAM using all 4 Lattice iCE40UP5K SB_SPRAM256KA blocks
// Bank A (3 blocks = 49,152 words): Holds initial eri_q (38,416), t2 (7,840), final aibj (1,600)
// Bank B (1 block  = 16,384 words): Holds t1 (10,976) and t3 (2,240)
`default_nettype none

module spram_pingpong (
    input  wire               clk,
    input  wire               a_to_b,  // 1: Read Bank A / Write Bank B | 0: Read Bank B / Write Bank A

    // Synchronous Read Port (1-cycle latency)
    input  wire        [15:0] rd_addr,
    output wire signed [15:0] rd_data,

    // Synchronous Write Port
    input  wire               wr_en,
    input  wire        [15:0] wr_addr,
    input  wire signed [15:0] wr_data
);

    // Route Read and Write buses to Bank A vs. Bank B based on a_to_b
    wire [15:0] addr_a = a_to_b ? rd_addr : wr_addr;
    wire        wen_a  = a_to_b ? 1'b0    : wr_en;

    wire [13:0] addr_b = a_to_b ? wr_addr[13:0] : rd_addr[13:0];
    wire        wen_b  = a_to_b ? wr_en         : 1'b0;

    // Bank A: Three 16K-word SPRAM blocks (Addresses 0 .. 49,151)
    wire wen_a0 = wen_a & (addr_a[15:14] == 2'b00);
    wire wen_a1 = wen_a & (addr_a[15:14] == 2'b01);
    wire wen_a2 = wen_a & (addr_a[15:14] == 2'b10);

    wire [15:0] rdata_a0, rdata_a1, rdata_a2;

    SB_SPRAM256KA spram_a0 (
        .ADDRESS(addr_a[13:0]), .DATAIN(wr_data), .MASKWREN(4'b1111),
        .WREN(wen_a0), .CHIPSELECT(1'b1), .CLOCK(clk),
        .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(rdata_a0)
    );

    SB_SPRAM256KA spram_a1 (
        .ADDRESS(addr_a[13:0]), .DATAIN(wr_data), .MASKWREN(4'b1111),
        .WREN(wen_a1), .CHIPSELECT(1'b1), .CLOCK(clk),
        .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(rdata_a1)
    );

    SB_SPRAM256KA spram_a2 (
        .ADDRESS(addr_a[13:0]), .DATAIN(wr_data), .MASKWREN(4'b1111),
        .WREN(wen_a2), .CHIPSELECT(1'b1), .CLOCK(clk),
        .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(rdata_a2)
    );

    // Bank B: One 16K-word SPRAM block (Addresses 0 .. 16,383)
    wire [15:0] rdata_b0;

    SB_SPRAM256KA spram_b0 (
        .ADDRESS(addr_b), .DATAIN(wr_data), .MASKWREN(4'b1111),
        .WREN(wen_b), .CHIPSELECT(1'b1), .CLOCK(clk),
        .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(rdata_b0)
    );

    // 1-Cycle Delayed Output MUX to match 1-cycle SPRAM read latency
    reg       a_to_b_q = 1'b0;
    reg [1:0] sel_a_q  = 2'b00;

    always @(posedge clk) begin
        a_to_b_q <= a_to_b;
        sel_a_q  <= addr_a[15:14];
    end

    wire [15:0] rdata_a = (sel_a_q == 2'b00) ? rdata_a0 :
                          (sel_a_q == 2'b01) ? rdata_a1 :
                                               rdata_a2;

    assign rd_data = a_to_b_q ? rdata_a : rdata_b0;

endmodule
`default_nettype wire
