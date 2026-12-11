// rtl/spi_worker.v
// SPI Mode 0 Worker synchronized to the FPGA 48 MHz system clock
`default_nettype none

module spi_worker (
    input  wire       clk,
    input  wire       rst,

    // Physical SPI pins connected to RP2350B Controller
    input  wire       spi_cs_n,   // Active-low Chip Select
    input  wire       spi_sck,    // Serial Clock
    input  wire       spi_mosi,   // Controller Out, Worker In
    output wire       spi_miso,   // Worker Out, Controller In

    // Internal byte stream interface to top.v
    output wire       frame_active, // High while spi_cs_n is low
    output reg        rx_valid,     // Pulses 1 clk cycle when a full byte arrives
    output reg  [7:0] rx_byte,      // Received byte
    input  wire       tx_load,      // Pulse 1 clk cycle to load next outgoing byte
    input  wire [7:0] tx_byte       // Byte to transmit back to Controller
);

    // 2-stage synchronizers to bring external SPI pins safely into 48 MHz clk domain
    reg [2:0] cs_sync   = 3'b111;
    reg [2:0] sck_sync  = 3'b000;
    reg [1:0] mosi_sync = 2'b00;

    always @(posedge clk) begin
        if (rst) begin
            cs_sync   <= 3'b111;
            sck_sync  <= 3'b000;
            mosi_sync <= 2'b00;
        end else begin
            cs_sync   <= {cs_sync[1:0],   spi_cs_n};
            sck_sync  <= {sck_sync[1:0],  spi_sck};
            mosi_sync <= {mosi_sync[0],   spi_mosi};
        end
    end

    wire cs_active = ~cs_sync[1];
    wire sck_rise  = (sck_sync[2:1] == 2'b01); // Sample MOSI on rising SCK (Mode 0)
    wire sck_fall  = (sck_sync[2:1] == 2'b10); // Shift MISO on falling SCK (Mode 0)
    wire mosi_bit  = mosi_sync[1];

    assign frame_active = cs_active;

    reg [2:0] bit_cnt  = 3'd0;
    reg [7:0] rx_shift = 8'd0;
    reg [7:0] tx_shift = 8'd0;
    reg [7:0] tx_buf   = 8'd0;
    reg       tx_ready = 1'b0;

    assign spi_miso = cs_active ? tx_shift[7] : 1'b0;

    always @(posedge clk) begin
        if (rst || !cs_active) begin
            bit_cnt  <= 3'd0;
            rx_valid <= 1'b0;
            tx_shift <= 8'd0;
            tx_ready <= 1'b0;
        end else begin
            rx_valid <= 1'b0;

            // Latch next byte from top.v into holding buffer
            if (tx_load) begin
                tx_buf   <= tx_byte;
                tx_ready <= 1'b1;
            end

            // SPI Mode 0 Rising Edge: Sample MOSI bit
            if (sck_rise) begin
                rx_shift <= {rx_shift[6:0], mosi_bit};
                if (bit_cnt == 3'd7) begin
                    rx_byte  <= {rx_shift[6:0], mosi_bit};
                    rx_valid <= 1'b1;
                    bit_cnt  <= 3'd0;
                end else begin
                    bit_cnt  <= bit_cnt + 3'd1;
                end
            end

            // SPI Mode 0 Falling Edge: Advance MISO bit (or load fresh tx_buf on byte boundary)
            if (sck_fall) begin
                if (bit_cnt == 3'd0 && tx_ready) begin
                    tx_shift <= tx_buf;
                    tx_ready <= 1'b0;
                end else begin
                    tx_shift <= {tx_shift[6:0], 1'b0};
                end
            end
        end
    end

endmodule
`default_nettype wire
