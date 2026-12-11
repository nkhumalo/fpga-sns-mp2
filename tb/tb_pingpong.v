// tb/tb_pingpong.v
// Tests 3+1 Ping-Pong SRAM: Load Bank A -> MAC -> Write Bank B -> Read Bank B
`timescale 1ns / 1ps

module tb_pingpong;
    reg               clk = 0;
    reg               rst = 1;

    // Ping-Pong SRAM controls
    reg               a_to_b  = 0;
    reg        [15:0] rd_addr = 0;
    wire signed [15:0] rd_data;
    reg               wr_en   = 0;
    reg        [15:0] wr_addr = 0;
    reg signed [15:0] wr_data = 0;

    // MO BRAM controls
    reg               bram_wen   = 0;
    reg        [7:0]  bram_addr  = 0;
    reg signed [15:0] bram_wdata = 0;
    wire signed [15:0] bram_rdata;

    // MAC controls
    reg               clear_acc = 0;
    reg               valid_in  = 0;
    wire signed [31:0] acc_raw;
    wire signed [15:0] quant_out;

    always #10 clk = ~clk;

    spram_pingpong u_mem (
        .clk(clk), .a_to_b(a_to_b),
        .rd_addr(rd_addr), .rd_data(rd_data),
        .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data)
    );

    mo_bram u_bram (
        .clk(clk), .wen(bram_wen), .addr(bram_addr),
        .wdata(bram_wdata), .rdata(bram_rdata)
    );

    mac16_unit u_mac (
        .clk(clk), .rst(rst), .clear_acc(clear_acc), .valid_in(valid_in),
        .a_in(rd_data), .b_in(bram_rdata), .shift_amt(5'd4),
        .acc_raw(acc_raw), .quant_out(quant_out)
    );

    initial begin
        #25 rst = 0;

        // 1. Load initial values into Bank A (a_to_b = 0 writes to Bank A)
        @(negedge clk);
        a_to_b = 0; wr_en = 1; bram_wen = 1;
        wr_addr = 16'd38413; wr_data = -16'sd32767; bram_addr = 8'd0; bram_wdata = 16'sd12; @(negedge clk);
        wr_addr = 16'd38414; wr_data =  16'sd8601;  bram_addr = 8'd1; bram_wdata = 16'sd12; @(negedge clk);
        wr_addr = 16'd38415; wr_data =  16'sd205;   bram_addr = 8'd2; bram_wdata = 16'sd12; @(negedge clk);
        wr_en = 0; bram_wen = 0;

        // 2. Pass 1: Read Bank A -> MAC -> Write Bank B (a_to_b = 1)
        a_to_b    = 1;
        clear_acc = 1;
        rd_addr   = 16'd38413; bram_addr = 8'd0; @(negedge clk);

        clear_acc = 0; valid_in = 1;
        rd_addr   = 16'd38414; bram_addr = 8'd1; @(negedge clk);
        rd_addr   = 16'd38415; bram_addr = 8'd2; @(negedge clk);
        @(negedge clk);
        valid_in  = 0;

        // Save MAC result (-17971) into Bank B at address 0
        wr_en   = 1;
        wr_addr = 16'd0;
        wr_data = quant_out;
        @(negedge clk);
        wr_en   = 0;

        // 3. Flip Ping-Pong (a_to_b = 0) to read back from Bank B at address 0
        a_to_b  = 0;
        rd_addr = 16'd0;
        @(negedge clk);

        #10;
        $display("Read back from Bank B[0] : %0d (Expected -17971)", rd_data);

        if (rd_data == -16'sd17971)
            $display("PASS: 3+1 Ping-Pong SRAM (49K Bank A <-> 16K Bank B) verified!");
        else
            $display("FAIL: Ping-Pong mismatch!");

        $finish;
    end
endmodule
