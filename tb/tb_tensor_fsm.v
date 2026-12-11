// tb/tb_tensor_fsm.v
// Full 4-Pass Integration Test: tensor_fsm + spram_pingpong + mo_bram + mac16_unit
`timescale 1ns / 1ps

module tb_tensor_fsm;
    reg clk = 0;
    reg rst = 1;
    always #10 clk = ~clk;

    // FSM control signals
    reg  start = 0;
    wire busy;
    wire done;

    // Wires driven by FSM
    wire        fsm_a_to_b;
    wire [15:0] fsm_rd_addr;
    wire        fsm_wr_en;
    wire [15:0] fsm_wr_addr;
    wire [7:0]  fsm_bram_addr;
    wire        fsm_clear_acc;
    wire        fsm_valid_in;
    wire [4:0]  fsm_shift_amt;

    // Testbench loader mux signals (used before start=1 and after done=1)
    reg               tb_mode      = 1;
    reg               tb_a_to_b    = 0;
    reg        [15:0] tb_rd_addr   = 0;
    reg               tb_wr_en     = 0;
    reg        [15:0] tb_wr_addr   = 0;
    reg signed [15:0] tb_wr_data   = 0;
    reg               tb_bram_wen  = 0;
    reg        [7:0]  tb_bram_addr = 0;
    reg signed [15:0] tb_bram_data = 0;

    wire signed [15:0] spram_rdata;
    wire signed [15:0] bram_rdata;
    wire signed [31:0] acc_raw;
    wire signed [15:0] quant_out;

    // Multiplex between Testbench Loader (when tb_mode=1) and Hardware FSM (when tb_mode=0)
    wire               mem_a_to_b  = tb_mode ? tb_a_to_b    : fsm_a_to_b;
    wire        [15:0] mem_rd_addr = tb_mode ? tb_rd_addr   : fsm_rd_addr;
    wire               mem_wr_en   = tb_mode ? tb_wr_en     : fsm_wr_en;
    wire        [15:0] mem_wr_addr = tb_mode ? tb_wr_addr   : fsm_wr_addr;
    wire signed [15:0] mem_wr_data = tb_mode ? tb_wr_data   : quant_out;
    wire        [7:0]  bram_addr   = tb_mode ? tb_bram_addr : fsm_bram_addr;

    // 1. Control Unit FSM (configured for 2x2x2x2 cube -> 1x2x1x2 output)
    tensor_fsm #(
        .N(2), .NOCC(2), .NVIR(1)
    ) u_fsm (
        .clk(clk), .rst(rst), .start(start), .busy(busy), .done(done),
        .shift_p1(5'd0), .shift_p2(5'd0), .shift_p3(5'd0), .shift_p4(5'd1),
        .a_to_b(fsm_a_to_b), .rd_addr(fsm_rd_addr),
        .wr_en(fsm_wr_en), .wr_addr(fsm_wr_addr),
        .bram_addr(fsm_bram_addr),
        .clear_acc(fsm_clear_acc), .valid_in(fsm_valid_in), .shift_amt(fsm_shift_amt)
    );

    // 2. 3+1 Ping-Pong SRAM
    spram_pingpong u_mem (
        .clk(clk), .a_to_b(mem_a_to_b),
        .rd_addr(mem_rd_addr), .rd_data(spram_rdata),
        .wr_en(mem_wr_en), .wr_addr(mem_wr_addr), .wr_data(mem_wr_data)
    );

    // 3. MO Coefficient Block RAM
    mo_bram u_bram (
        .clk(clk), .wen(tb_bram_wen), .addr(bram_addr),
        .wdata(tb_bram_data), .rdata(bram_rdata)
    );

    // 4. SB_MAC16 ALU
    mac16_unit u_mac (
        .clk(clk), .rst(rst),
        .clear_acc(fsm_clear_acc), .valid_in(fsm_valid_in),
        .a_in(spram_rdata), .b_in(bram_rdata), .shift_amt(fsm_shift_amt),
        .acc_raw(acc_raw), .quant_out(quant_out)
    );

    integer idx;
    reg signed [15:0] out0, out1, out2, out3;

    initial begin
        #25 rst = 0;

        // Step 1: Load 16-element 4D tensor [1..16] into Bank A (tb_a_to_b = 0 writes Bank A)
        @(negedge clk);
        tb_mode = 1; tb_a_to_b = 0; tb_wr_en = 1;
        for (idx = 0; idx < 16; idx = idx + 1) begin
            tb_wr_addr = idx[15:0];
            tb_wr_data = idx[15:0] + 16'sd1;
            @(negedge clk);
        end
        tb_wr_en = 0;

        // Step 2: Load mo_occ = [1, 2, 3, 4] at BRAM[0..3] and mo_vir = [5, 6] at BRAM[4..5]
        tb_bram_wen = 1;
        tb_bram_addr = 8'd0; tb_bram_data = 16'sd1; @(negedge clk);
        tb_bram_addr = 8'd1; tb_bram_data = 16'sd2; @(negedge clk);
        tb_bram_addr = 8'd2; tb_bram_data = 16'sd3; @(negedge clk);
        tb_bram_addr = 8'd3; tb_bram_data = 16'sd4; @(negedge clk);
        tb_bram_addr = 8'd4; tb_bram_data = 16'sd5; @(negedge clk);
        tb_bram_addr = 8'd5; tb_bram_data = 16'sd6; @(negedge clk);
        tb_bram_wen = 0;

        // Step 3: Hand bus control to FSM and pulse start = 1!
        tb_mode = 0;
        start   = 1;
        @(negedge clk);
        start   = 0;

        // Wait automatically until FSM finishes all 4 passes and raises done = 1!
        wait (done == 1'b1);
        @(negedge clk);

        // Step 4: Read final 4-element tensor out of Bank A (tb_a_to_b = 1 reads Bank A)
        tb_mode = 1; tb_a_to_b = 1;
        tb_rd_addr = 16'd0; @(negedge clk); out0 = spram_rdata;
        tb_rd_addr = 16'd1; @(negedge clk); out1 = spram_rdata;
        tb_rd_addr = 16'd2; @(negedge clk); out2 = spram_rdata;
        tb_rd_addr = 16'd3; @(negedge clk); out3 = spram_rdata;

        $display("Final 4-Pass Hardware Output : [%0d, %0d, %0d, %0d]", out0, out1, out2, out3);
        $display("Expected Exact Tensor Output : [9878, 14696, 14333, 21318]");

        if (out0 == 16'sd9878 && out1 == 16'sd14696 && out2 == 16'sd14333 && out3 == 16'sd21318)
            $display("PASS: Autonomous 4-Pass Tensor Engine FSM verified bit-for-bit!");
        else
            $display("FAIL: Output mismatch!");

        $finish;
    end
endmodule
