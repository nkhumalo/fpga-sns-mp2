// rtl/top.v
// Top-Level MP2 Four-Index Transformation Accelerator for pico2-ice (iCE40UP5K-SG48)
`default_nettype none

module top #(
    parameter integer N        = 14,
    parameter integer NOCC     = 10,
    parameter integer NVIR     = 4,
    parameter integer SIM_MODE = 0   // 0 = Use physical SB_HFOSC 48MHz, 1 = Use sim_clk
) (
    input  wire sim_clk,
    input  wire spi_cs_n,
    input  wire spi_sck,
    input  wire spi_mosi,
    output wire spi_miso,
    output wire led_busy_n,
    output wire led_done_n
);

    // 1. System Clock (48 MHz Internal HFOSC on physical FPGA, or sim_clk in testbench)
    wire clk;
    generate
        if (SIM_MODE == 0) begin : gen_hw_clk
            SB_HFOSC #(
                .CLKHF_DIV("0b10")// 10 = 12.0 MHz (passes 20.83 MHz Fmax cleanly!)
            ) u_hfosc (
                .CLKHFPU(1'b1),
                .CLKHFEN(1'b1),
                .CLKHF(clk)
            );
        end else begin : gen_sim_clk
            assign clk = sim_clk;
        end
    endgenerate

    // Power-on reset (holds rst=1 for first 15 clock cycles)
    reg [3:0] por_cnt = 4'd0;
    wire      rst     = (por_cnt != 4'd15);
    always @(posedge clk) begin
        if (por_cnt != 4'd15)
            por_cnt <= por_cnt + 4'd1;
    end

    // 2. SPI Worker Interface
    wire       frame_active;
    wire       rx_valid;
    wire [7:0] rx_byte;
    reg        tx_load = 1'b0;
    reg  [7:0] tx_byte = 8'd0;

    wire spi_miso_inner;
    assign spi_miso = spi_cs_n ? 1'bz : spi_miso_inner;

    spi_worker u_spi (
        .clk(clk), .rst(rst),
        .spi_cs_n(spi_cs_n), .spi_sck(spi_sck),
        .spi_mosi(spi_mosi), .spi_miso(spi_miso_inner), // <-- Must say spi_miso_inner here!
        .frame_active(frame_active),
        .rx_valid(rx_valid), .rx_byte(rx_byte),
        .tx_load(tx_load),   .tx_byte(tx_byte)
    );
    // 2. SPI Worker Interface
    //wire       frame_active;
    //wire       rx_valid;
    //wire [7:0] rx_byte;
    //reg        tx_load = 1'b0;
    //reg  [7:0] tx_byte = 8'd0;

    //wire spi_miso_inner;
    //assign spi_miso = spi_cs_n ? 1'bz : spi_miso_inner;

    //spi_worker u_spi (
      //  .clk(clk), .rst(rst),
        //.spi_cs_n(spi_cs_n), .spi_sck(spi_sck),
        //.spi_mosi(spi_mosi), .spi_miso(spi_miso),
        //.frame_active(frame_active),
        //.rx_valid(rx_valid), .rx_byte(rx_byte),
        //.tx_load(tx_load),   .tx_byte(tx_byte)
    //);

    // 3. Tensor Engine Signals & 32-bit Hardware Cycle Counter
    reg         fsm_start = 1'b0;
    wire        fsm_busy;
    wire        fsm_done;
    reg  [4:0]  shift_p1 = 5'd0, shift_p2 = 5'd0, shift_p3 = 5'd0, shift_p4 = 5'd0;
    reg  [31:0] cycle_cnt = 32'd0;
    reg         latched_done = 1'b0;

    always @(posedge clk) begin
        if (rst || fsm_start) begin
            cycle_cnt    <= 32'd0;
            latched_done <= 1'b0;
        end else begin
            if (fsm_busy)
                cycle_cnt <= cycle_cnt + 32'd1;
            if (fsm_done)
                latched_done <= 1'b1;
        end
    end

    assign led_busy_n = ~fsm_busy;
    assign led_done_n = ~latched_done;

    // 4. SPI Command Decoder & Host Memory Access Controller
    localparam [7:0] CMD_NONE         = 8'h00;
    localparam [7:0] CMD_LOAD_SPRAM   = 8'h01;
    localparam [7:0] CMD_LOAD_BRAM    = 8'h02;
    localparam [7:0] CMD_START_SHIFTS = 8'h03;
    localparam [7:0] CMD_READ_STATUS  = 8'h04;
    localparam [7:0] CMD_READ_SPRAM   = 8'h05;

    reg [7:0]  cur_cmd        = CMD_NONE;
    reg        byte_phase     = 1'b0;
    reg [7:0]  hi_byte_buf    = 8'd0;
    reg [2:0]  sub_idx        = 3'd0;
    reg        host_spram_wen = 1'b0;
    reg        host_bram_wen  = 1'b0;
    reg [15:0] host_addr      = 16'd0;
    reg signed [15:0] host_wdata     = 16'd0;
    reg [15:0] rd_word_latch  = 16'sd0;

    wire signed [15:0] spram_rdata;

    always @(posedge clk) begin
        if (rst || !frame_active) begin
            cur_cmd        <= CMD_NONE;
            byte_phase     <= 1'b0;
            sub_idx        <= 3'd0;
            host_spram_wen <= 1'b0;
            host_bram_wen  <= 1'b0;
            host_addr      <= 16'd0;
            fsm_start      <= 1'b0;
            tx_load        <= 1'b0;
        end else begin
            host_spram_wen <= 1'b0;
            host_bram_wen  <= 1'b0;
            fsm_start      <= 1'b0;
            tx_load        <= 1'b0;

            if (rx_valid) begin
                if (cur_cmd == CMD_NONE) begin
                    cur_cmd    <= rx_byte;
                    byte_phase <= 1'b0;
                    sub_idx    <= 3'd0;

                    if (rx_byte == CMD_READ_STATUS) begin
                        tx_byte   <= {6'd0, latched_done, fsm_busy};
                        tx_load   <= 1'b1;
                        host_addr <= 16'd0;
                    end else if (rx_byte == CMD_READ_SPRAM) begin
                        // Bank A[0] is already prefetched on spram_rdata! Load High byte & prefetch Word 1!
                        rd_word_latch <= spram_rdata;
                        tx_byte       <= spram_rdata[15:8];
                        tx_load       <= 1'b1;
                        host_addr     <= 16'd1;
                    end else begin
                        host_addr <= 16'd0;
                    end
                end else begin
                    case (cur_cmd)
                        CMD_LOAD_SPRAM: begin
                            if (!byte_phase) begin
                                hi_byte_buf <= rx_byte;
                                byte_phase  <= 1'b1;
                            end else begin
                                host_wdata     <= {hi_byte_buf, rx_byte};
                                host_spram_wen <= 1'b1;
                                byte_phase     <= 1'b0;
                            end
                        end

                        CMD_LOAD_BRAM: begin
                            if (!byte_phase) begin
                                hi_byte_buf <= rx_byte;
                                byte_phase  <= 1'b1;
                            end else begin
                                host_wdata    <= {hi_byte_buf, rx_byte};
                                host_bram_wen <= 1'b1;
                                byte_phase    <= 1'b0;
                            end
                        end

                        CMD_START_SHIFTS: begin
                            case (sub_idx)
                                3'd0: begin shift_p1 <= rx_byte[4:0]; sub_idx <= 3'd1; end
                                3'd1: begin shift_p2 <= rx_byte[4:0]; sub_idx <= 3'd2; end
                                3'd2: begin shift_p3 <= rx_byte[4:0]; sub_idx <= 3'd3; end
                                3'd3: begin
                                    shift_p4  <= rx_byte[4:0];
                                    fsm_start <= 1'b1;
                                    sub_idx   <= 3'd4;
                                end
                                default: ;
                            endcase
                        end

                        CMD_READ_STATUS: begin
                            case (sub_idx)
                                3'd0: begin tx_byte <= cycle_cnt[31:24]; tx_load <= 1'b1; sub_idx <= 3'd1; end
                                3'd1: begin tx_byte <= cycle_cnt[23:16]; tx_load <= 1'b1; sub_idx <= 3'd2; end
                                3'd2: begin tx_byte <= cycle_cnt[15:8];  tx_load <= 1'b1; sub_idx <= 3'd3; end
                                3'd3: begin tx_byte <= cycle_cnt[7:0];   tx_load <= 1'b1; sub_idx <= 3'd4; end
                                default: ;
                            endcase
                        end

                        CMD_READ_SPRAM: begin
                            if (!byte_phase) begin
                                // High byte just shifted out; queue Low byte of current word
                                tx_byte    <= rd_word_latch[7:0];
                                tx_load    <= 1'b1;
                                byte_phase <= 1'b1;
                            end else begin
                                // Low byte just shifted out; latch prefetched next word & advance host_addr!
                                rd_word_latch <= spram_rdata;
                                tx_byte       <= spram_rdata[15:8];
                                tx_load       <= 1'b1;
                                host_addr     <= host_addr + 16'd1;
                                byte_phase    <= 1'b0;
                            end
                        end

                        default: ;
                    endcase
                end
            end

            if (host_spram_wen || host_bram_wen) begin
                host_addr <= host_addr + 16'd1;
            end
        end
    end

    // 5. Connect Tensor FSM + Ping-Pong SRAM + MO BRAM + MAC16
    wire        fsm_a_to_b;
    wire [15:0] fsm_rd_addr;
    wire        fsm_wr_en;
    wire [15:0] fsm_wr_addr;
    wire [7:0]  fsm_bram_addr;
    wire        fsm_clear_acc;
    wire        fsm_valid_in;
    wire [4:0]  fsm_shift_amt;

    wire signed [15:0] bram_rdata;
    wire signed [31:0] acc_raw;
    wire signed [15:0] quant_out;

    // Pipeline register between barrel shifter and SPRAM write port
    reg signed [15:0] quant_reg = 16'sd0;
    always @(posedge clk) begin
        quant_reg <= quant_out;
    end

    // When idle, default a_to_b = 1 (pointing read port at Bank A) except on the 1 cycle host writes Bank A!
    wire               mem_a_to_b  = fsm_busy ? fsm_a_to_b    : ~host_spram_wen;
    wire        [15:0] mem_rd_addr = fsm_busy ? fsm_rd_addr   : host_addr;
    wire               mem_wr_en   = fsm_busy ? fsm_wr_en     : host_spram_wen;
    wire        [15:0] mem_wr_addr = fsm_busy ? fsm_wr_addr   : host_addr;
    wire signed [15:0] mem_wr_data = fsm_busy ? quant_out     : host_wdata;
    wire        [7:0]  bram_addr   = fsm_busy ? fsm_bram_addr : host_addr[7:0];

    tensor_fsm #(
        .N(N), .NOCC(NOCC), .NVIR(NVIR)
    ) u_fsm (
        .clk(clk), .rst(rst),
        .start(fsm_start), .busy(fsm_busy), .done(fsm_done),
        .shift_p1(shift_p1), .shift_p2(shift_p2),
        .shift_p3(shift_p3), .shift_p4(shift_p4),
        .a_to_b(fsm_a_to_b), .rd_addr(fsm_rd_addr),
        .wr_en(fsm_wr_en),   .wr_addr(fsm_wr_addr),
        .bram_addr(fsm_bram_addr),
        .clear_acc(fsm_clear_acc), .valid_in(fsm_valid_in), .shift_amt(fsm_shift_amt)
    );

    spram_pingpong u_mem (
        .clk(clk), .a_to_b(mem_a_to_b),
        .rd_addr(mem_rd_addr), .rd_data(spram_rdata),
        .wr_en(mem_wr_en), .wr_addr(mem_wr_addr), .wr_data(mem_wr_data)
    );

    mo_bram u_bram (
        .clk(clk), .wen(host_bram_wen), .addr(bram_addr),
        .wdata(host_wdata), .rdata(bram_rdata)
    );

    mac16_unit u_mac (
        .clk(clk), .rst(rst),
        .clear_acc(fsm_clear_acc), .valid_in(fsm_valid_in),
        .a_in(spram_rdata), .b_in(bram_rdata), .shift_amt(fsm_shift_amt),
        .acc_raw(acc_raw), .quant_out(quant_out)
    );

endmodule
`default_nettype wire