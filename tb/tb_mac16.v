// tb/tb_mac16.v
`timescale 1ns / 1ps

module tb_mac16;
    reg               clk = 0;
    reg               rst = 1;
    reg               clear_acc = 0;
    reg               valid_in = 0;
    reg signed [15:0] a_in = 0;
    reg signed [15:0] b_in = 0;
    reg        [4:0]  shift_amt = 5'd4;

    wire signed [31:0] acc_raw;
    wire signed [15:0] quant_out;

    // 48 MHz clock (~10ns half-period)
    always #10 clk = ~clk;

    mac16_unit dut (
        .clk(clk),
        .rst(rst),
        .clear_acc(clear_acc),
        .valid_in(valid_in),
        .a_in(a_in),
        .b_in(b_in),
        .shift_amt(shift_amt),
        .acc_raw(acc_raw),
        .quant_out(quant_out)
    );

    initial begin
        // 1. Release reset
        #25 rst = 0;

        // 2. Pulse clear_acc for 1 clock cycle to zero accumulator
        @(negedge clk);
        clear_acc = 1;
        @(negedge clk);
        clear_acc = 0;

        // 3. Stream your 3-element Python test vector: [-32767, 8601, 205] dot [12, 12, 12]
        valid_in = 1;
        a_in = -16'sd32767; b_in = 16'sd12; @(negedge clk); // Cycle 1: -393,204
        a_in =  16'sd8601;  b_in = 16'sd12; @(negedge clk); // Cycle 2: +103,212 -> -289,992
        a_in =  16'sd205;   b_in = 16'sd12; @(negedge clk); // Cycle 3: +2,460   -> -287,532
        valid_in = 0;

        #10;
        $display("--------------------------------------------------");
        $display("Expected Raw 32-bit Acc : -287532 | Got: %0d", acc_raw);
        $display("Expected Shifted int16  :  -17971 | Got: %0d", quant_out);
        $display("--------------------------------------------------");

        if (acc_raw == -32'sd287532 && quant_out == -16'sd17971)
            $display("PASS: SB_MAC16 matches Python hardware_mac_stage bit-for-bit!");
        else
            $display("FAIL: Mismatch detected!");

        $finish;
    end
endmodule
