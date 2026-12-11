// rtl/tensor_fsm.v
// Hardware Finite State Machine (Control Unit) for 4-Pass AO-to-MO Tensor Contraction
// Automatically executes Pass 1 (A->B), Pass 2 (B->A), Pass 3 (A->B), Pass 4 (B->A)
`default_nettype none

module tensor_fsm #(
    parameter integer N    = 14,
    parameter integer NOCC = 10,
    parameter integer NVIR = 4
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,      // Pulse 1 cycle to launch all 4 passes
    output reg         busy,       // High while the 4 passes are running
    output reg         done,       // Pulses high when Pass 4 finishes

    // Per-pass bit-shift amounts from host
    input  wire [4:0]  shift_p1,
    input  wire [4:0]  shift_p2,
    input  wire [4:0]  shift_p3,
    input  wire [4:0]  shift_p4,

    // Control signals to spram_pingpong
    output wire        a_to_b,
    output reg  [15:0] rd_addr,
    output reg         wr_en,
    output reg  [15:0] wr_addr,

    // Control signal to mo_bram
    output reg  [7:0]  bram_addr,

    // Control signals to mac16_unit
    output reg         clear_acc,
    output reg         valid_in,
    output reg  [4:0]  shift_amt
);

    // Precomputed dimension constants for the 4 passes (Vir-First: V, O, V, O)
    localparam [15:0] R_P1 = N * N * N;           // 2744 for Water Dimer
    localparam [15:0] R_P2 = N * N * NVIR;        // 784
    localparam [15:0] R_P3 = N * NVIR * NOCC;     // 560
    localparam [15:0] R_P4 = NVIR * NOCC * NVIR;  // 160

    localparam [7:0]  MO_OCC_BASE = 0;            // mo_occ starts at BRAM[0]
    localparam [7:0]  MO_VIR_BASE = N * NOCC;     // mo_vir starts at BRAM[140]

    // FSM States
    localparam [2:0] S_IDLE       = 3'd0;
    localparam [2:0] S_PREP       = 3'd1;
    localparam [2:0] S_STREAM     = 3'd2;
    localparam [2:0] S_FINISH_MAC = 3'd3;
    localparam [2:0] S_WRITE      = 3'd4;

    reg [2:0]  state    = S_IDLE;
    reg [1:0]  pass_idx = 2'd0;   // 0=Pass1, 1=Pass2, 2=Pass3, 3=Pass4
    reg [15:0] r_idx    = 16'd0;  // Outer loop: 0 .. cur_R - 1
    reg [7:0]  k_idx    = 8'd0;   // Middle loop: 0 .. cur_K - 1
    reg [4:0]  p_cnt    = 5'd0;   // Inner dot-product loop: 0 .. N - 1

    // Even passes (0, 2) read Bank A -> write Bank B; Odd passes (1, 3) read Bank B -> write Bank A
    assign a_to_b = (pass_idx == 2'd0) || (pass_idx == 2'd2);

    // Lookup current pass bounds (cur_R, cur_K, cur_mo_base, shift_amt)
    reg [15:0] cur_R;
    reg [7:0]  cur_K;
    reg [7:0]  cur_mo_base;

    always @(*) begin
        case (pass_idx)
            2'd0: begin
                cur_R       = R_P1;
                cur_K       = NVIR[7:0];
                cur_mo_base = MO_VIR_BASE;
                shift_amt   = shift_p1;
            end
            2'd1: begin
                cur_R       = R_P2;
                cur_K       = NOCC[7:0];
                cur_mo_base = MO_OCC_BASE;
                shift_amt   = shift_p2;
            end
            2'd2: begin
                cur_R       = R_P3;
                cur_K       = NVIR[7:0];
                cur_mo_base = MO_VIR_BASE;
                shift_amt   = shift_p3;
            end
            default: begin
                cur_R       = R_P4;
                cur_K       = NOCC[7:0];
                cur_mo_base = MO_OCC_BASE;
                shift_amt   = shift_p4;
            end
        endcase
    end

    // Main Control State Machine
    always @(posedge clk) begin
        if (rst) begin
            state     <= S_IDLE;
            busy      <= 1'b0;
            done      <= 1'b0;
            pass_idx  <= 2'd0;
            r_idx     <= 16'd0;
            k_idx     <= 8'd0;
            p_cnt     <= 5'd0;
            rd_addr   <= 16'd0;
            wr_en     <= 1'b0;
            wr_addr   <= 16'd0;
            bram_addr <= 8'd0;
            clear_acc <= 1'b0;
            valid_in  <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    wr_en     <= 1'b0;
                    clear_acc <= 1'b0;
                    valid_in  <= 1'b0;
                    if (start) begin
                        busy     <= 1'b1;
                        done     <= 1'b0;
                        pass_idx <= 2'd0;
                        r_idx    <= 16'd0;
                        k_idx    <= 8'd0;
                        wr_addr  <= 16'd0;
                        state    <= S_PREP;
                    end
                end

                // Request element p=0 from both RAMs and clear MAC accumulator
                S_PREP: begin
                    wr_en     <= 1'b0;
                    rd_addr   <= r_idx;
                    bram_addr <= cur_mo_base + k_idx;
                    clear_acc <= 1'b1;
                    valid_in  <= 1'b0;
                    p_cnt     <= 5'd0;
                    state     <= S_STREAM;
                end

                // Stream elements p=0..N-1 into MAC at 1 element per clock cycle
                S_STREAM: begin
                    clear_acc <= 1'b0;
                    valid_in  <= 1'b1;
                    if (p_cnt == N[4:0] - 5'd1) begin
                        state <= S_FINISH_MAC;
                    end else begin
                        rd_addr   <= rd_addr + cur_R;
                        bram_addr <= bram_addr + cur_K;
                        p_cnt     <= p_cnt + 5'd1;
                    end
                end

                // Latch final p=N-1 product into accumulator and assert SRAM write enable
                S_FINISH_MAC: begin
                    valid_in <= 1'b0;
                    wr_en    <= 1'b1;
                    state    <= S_WRITE;
                end

                // Write quantized int16 to output SRAM bank and advance loop counters
                S_WRITE: begin
                    wr_en <= 1'b0;
                    if (k_idx + 8'd1 < cur_K) begin
                        k_idx   <= k_idx + 8'd1;
                        wr_addr <= wr_addr + 16'd1;
                        state   <= S_PREP;
                    end else begin
                        k_idx <= 8'd0;
                        if (r_idx + 16'd1 < cur_R) begin
                            r_idx   <= r_idx + 16'd1;
                            wr_addr <= wr_addr + 16'd1;
                            state   <= S_PREP;
                        end else begin
                            r_idx   <= 16'd0;
                            wr_addr <= 16'd0;
                            if (pass_idx < 2'd3) begin
                                pass_idx <= pass_idx + 2'd1;
                                state    <= S_PREP;
                            end else begin
                                busy  <= 1'b0;
                                done  <= 1'b1;
                                state <= S_IDLE;
                            end
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
`default_nettype wire
