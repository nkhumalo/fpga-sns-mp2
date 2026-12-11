// tb/tb_top_spi.v
// Full-Chip End-to-End Test over the 4 physical SPI pins!
`timescale 1ns / 1ps

module tb_top_spi;
    reg  clk      = 0;
    reg  spi_cs_n = 1;
    reg  spi_sck  = 0;
    reg  spi_mosi = 0;
    wire spi_miso;
    wire led_busy_n;
    wire led_done_n;

    // 48 MHz FPGA internal clock (~10ns half-period)
    always #10 clk = ~clk;

    top #(
        .N(2), .NOCC(2), .NVIR(1), .SIM_MODE(1)
    ) dut (
        .sim_clk(clk),
        .spi_cs_n(spi_cs_n),
        .spi_sck(spi_sck),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .led_busy_n(led_busy_n),
        .led_done_n(led_done_n)
    );

    // Helper task: Bit-bang 1 byte over SPI Mode 0 (~6 MHz SCK) and capture returned MISO byte
    task spi_xfer_byte(input [7:0] tx, output [7:0] rx);
        integer b;
        begin
            for (b = 7; b >= 0; b = b - 1) begin
                spi_mosi = tx[b];
                #80 spi_sck = 1'b1; // Rising edge: worker samples MOSI, TB samples MISO
                rx[b] = spi_miso;
                #80 spi_sck = 1'b0; // Falling edge: worker shifts next MISO bit
            end
        end
    endtask

    // Helper task: Send a 16-bit big-endian signed integer over SPI
    task spi_send_int16(input signed [15:0] val);
        reg [7:0] dummy;
        begin
            spi_xfer_byte(val[15:8], dummy);
            spi_xfer_byte(val[7:0],  dummy);
        end
    endtask

    integer i;
    reg [7:0] status_byte, cyc3, cyc2, cyc1, cyc0, hi_b, lo_b, dummy;
    reg [31:0] hw_cycles;
    reg signed [15:0] res [0:3];

    initial begin
        // Wait for FPGA internal 15-cycle power-on reset
        #500;

        // 1. SPI Command 0x01: Load 16-word tensor [1..16] into Bank A
        spi_cs_n = 0; #100;
        spi_xfer_byte(8'h01, dummy);
        for (i = 1; i <= 16; i = i + 1) begin
            spi_send_int16(i[15:0]);
        end
        #100; spi_cs_n = 1; #200;

        // 2. SPI Command 0x02: Load mo_occ [1,2,3,4] + mo_vir [5,6] into Block RAM
        spi_cs_n = 0; #100;
        spi_xfer_byte(8'h02, dummy);
        spi_send_int16(16'sd1); spi_send_int16(16'sd2);
        spi_send_int16(16'sd3); spi_send_int16(16'sd4);
        spi_send_int16(16'sd5); spi_send_int16(16'sd6);
        #100; spi_cs_n = 1; #200;

        // 3. SPI Command 0x03: Send shifts [0, 0, 0, 1] and trigger start!
        spi_cs_n = 0; #100;
        spi_xfer_byte(8'h03, dummy);
        spi_xfer_byte(8'd0, dummy);
        spi_xfer_byte(8'd0, dummy);
        spi_xfer_byte(8'd0, dummy);
        spi_xfer_byte(8'd1, dummy);
        #100; spi_cs_n = 1;

        // Wait a few microseconds for FPGA to finish all 4 passes, then poll 0x04!
        #5000;
        spi_cs_n = 0; #100;
        spi_xfer_byte(8'h04, dummy);
        spi_xfer_byte(8'h00, status_byte);
        spi_xfer_byte(8'h00, cyc3);
        spi_xfer_byte(8'h00, cyc2);
        spi_xfer_byte(8'h00, cyc1);
        spi_xfer_byte(8'h00, cyc0);
        #100; spi_cs_n = 1; #200;

        hw_cycles = {cyc3, cyc2, cyc1, cyc0};

        // 5. SPI Command 0x05: Read back final 4-word tensor from Bank A!
        spi_cs_n = 0; #100;
        spi_xfer_byte(8'h05, dummy); // Command byte (prefetches word 0!)
        for (i = 0; i < 4; i = i + 1) begin
            spi_xfer_byte(8'h00, hi_b);
            spi_xfer_byte(8'h00, lo_b);
            res[i] = {hi_b, lo_b};
        end
        #100; spi_cs_n = 1; #200;

        $display("SPI Status Byte (bit1=done)  : 0x%02x | Hardware Cycles: %0d", status_byte, hw_cycles);
        $display("SPI Readout Over MISO Wire   : [%0d, %0d, %0d, %0d]", res[0], res[1], res[2], res[3]);
        $display("Expected Exact Tensor Output : [9878, 14696, 14333, 21318]");

        if (status_byte == 8'h02 && res[0] == 16'sd9878 && res[1] == 16'sd14696 &&
            res[2] == 16'sd14333 && res[3] == 16'sd21318)
            $display("PASS: Full FPGA Chip (SPI -> SRAM -> 4-Pass FSM+DSP -> SPI) verified!");
        else
            $display("FAIL: Check SPI protocol timing!");

        $finish;
    end
endmodule
