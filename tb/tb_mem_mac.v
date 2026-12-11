// tb/tb_mem_mac.v
// Integration test: Write to SPRAM + MO_BRAM, then stream into SB_MAC16!
`timescale 1ns / 1ps

module tb_mem_mac;
    reg               clk = 0;
    reg               rst = 1;

    // Memory control knobs
    reg               mem_wen = 0;
    reg        [14:0] spram_addr = 0;
    reg        [7:0]  bram_addr = 0;
    reg signed [15:0] spram_wdata = 0;
    reg signed [15:0] bram_wdata = 0;

    // Wires connecting RAM outputs -> MAC inputs!
    wire signed [15:0] spram_rdata;
    wire signed [15:0] bram_rdata;

    // MAC control knobs & outputs
    reg               clear_acc = 0;
    reg               valid_in = 0;
    wire signed [31:0] acc_raw;
    wire signed [15:0] quant_out;

    always #10 clk = ~clk;

    // 1. Instantiate 64 KB SPRAM Bank (Port A source)
    spram_bank u_spram (
        .clk(clk),
        .wen(mem_wen),
        .addr(spram_addr),
        .wdata(spram_wdata),
        .rdata(spram_rdata)
    );

    // 2. Instantiate MO Block RAM (Port B source)
    mo_bram u_bram (
        .clk(clk),
        .wen(mem_wen),
        .addr(bram_addr),
        .wdata(bram_wdata),
        .rdata(bram_rdata)
    );

    // 3. Instantiate MAC16 Unit wired directly to RAM outputs!
    mac16_unit u_mac (
        .clk(clk),
        .rst(rst),
        .clear_acc(clear_acc),
        .valid_in(valid_in),
        .a_in(spram_rdata),     // <-- Wired straight from SPRAM!
        .b_in(bram_rdata),      // <-- Wired straight from Block RAM!
        .shift_amt(5'd4),
        .acc_raw(acc_raw),
        .quant_out(quant_out)
    );

    initial begin
        #25 rst = 0;

        // --- PHASE A: Load numbers into SPRAM & Block RAM ---
        @(negedge clk);
        mem_wen = 1;
        spram_addr = 15'd0; spram_wdata = -16'sd32767; bram_addr = 8'd0; bram_wdata = 16'sd12; @(negedge clk);
        spram_addr = 15'd1; spram_wdata =  16'sd8601;  bram_addr = 8'd1; bram_wdata = 16'sd12; @(negedge clk);
        spram_addr = 15'd2; spram_wdata =  16'sd205;   bram_addr = 8'd2; bram_wdata = 16'sd12; @(negedge clk);
        mem_wen = 0;

        // --- PHASE B: Read from RAMs into MAC (1-cycle RAM read latency!) ---
        // Request addr 0 while clearing accumulator; data 0 arrives after next posedge!
        clear_acc = 1;
        spram_addr = 15'd0; bram_addr = 8'd0; @(negedge clk);

        // Data 0 is now on rdata! Turn on valid_in and request addr 1
        clear_acc = 0;
        valid_in  = 1;
        spram_addr = 15'd1; bram_addr = 8'd1; @(negedge clk); // Multiplies Element 0

        // Data 1 is now on rdata! Request addr 2
        spram_addr = 15'd2; bram_addr = 8'd2; @(negedge clk); // Multiplies Element 1

        // Data 2 is now on rdata!
        @(negedge clk);                                       // Multiplies Element 2
        valid_in = 0;

        #10;
        $display("--------------------------------------------------");
        $display("SPRAM + BRAM -> MAC Raw Acc : %0d (Expected -287532)", acc_raw);
        $display("SPRAM + BRAM -> MAC Shifted : %0d (Expected  -17971)", quant_out);
        $display("--------------------------------------------------");

        if (acc_raw == -32'sd287532 && quant_out == -16'sd17971)
            $display("PASS: SPRAM + Block RAM + SB_MAC16 pipeline works!");
        else
            $display("FAIL: Check pipeline timing!");

        $finish;
    end
endmodule
