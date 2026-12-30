// UART TX 8N1. NCO phase is kept across bytes so back-to-back frames have no idle gap.
// Default BAUD is 3_022_500, +0.75% over the 3 Mbaud RX rate.

module uart_tx #(
    parameter int unsigned CLK_HZ = 100_000_000,
    parameter int unsigned BAUD   = 3_022_500
)(
    input  logic       clk_i,
    input  logic       rst_i,
    input  logic [7:0] data_i,
    input  logic       start_i,
    output logic       tx_o,
    output logic       busy_o,
    output logic       ready_o
);

    localparam int unsigned ACC_W = $clog2(CLK_HZ + BAUD + 1);

    typedef enum logic [1:0] {
        ST_IDLE,
        ST_START,
        ST_DATA,
        ST_STOP
    } state_t;

    state_t state_q;
    logic [ACC_W-1:0] acc_q;
    logic [2:0] bit_idx_q;
    logic [7:0] shifter_q;
    logic tx_q;
    logic busy_q;

    state_t state_d;
    logic [ACC_W-1:0] acc_d;
    logic [2:0] bit_idx_d;
    logic [7:0] shifter_d;
    logic tx_d;
    logic busy_d;
    logic baud_tick;
    logic [ACC_W-1:0] acc_sum;
    logic stop_done;

    assign acc_sum = acc_q + ACC_W'(BAUD);
    assign baud_tick = (state_q != ST_IDLE) && (acc_sum >= ACC_W'(CLK_HZ));
    assign stop_done = (state_q == ST_STOP) && baud_tick;
    assign tx_o = tx_q;
    assign busy_o = busy_q;
    assign ready_o = (state_q == ST_IDLE) || stop_done;

    always_comb begin
        state_d = state_q;
        acc_d = acc_q;
        bit_idx_d = bit_idx_q;
        shifter_d = shifter_q;
        tx_d = tx_q;
        busy_d = busy_q;

        if (state_q == ST_IDLE) begin
            tx_d = 1'b1;
            busy_d = 1'b0;
            if (start_i) begin
                state_d = ST_START;
                shifter_d = data_i;
                tx_d = 1'b0;
                busy_d = 1'b1;
                acc_d = '0;
            end else begin
                acc_d = '0;
            end
        end else begin
            if (acc_sum >= ACC_W'(CLK_HZ)) begin
                acc_d = acc_sum - ACC_W'(CLK_HZ);
            end else begin
                acc_d = acc_sum;
            end

            if (baud_tick) begin
                case (state_q)
                    ST_START: begin
                        state_d = ST_DATA;
                        bit_idx_d = 3'd0;
                        tx_d = shifter_q[bit_idx_d];
                    end

                    ST_DATA: begin
                        if (bit_idx_q == 3'd7) begin
                            state_d = ST_STOP;
                            tx_d = 1'b1;
                        end else begin
                            bit_idx_d = bit_idx_q + 3'd1;
                            tx_d = shifter_q[bit_idx_q + 3'd1];
                        end
                    end

                    ST_STOP: begin
                        if (start_i) begin
                            state_d = ST_START;
                            shifter_d = data_i;
                            tx_d = 1'b0;
                            busy_d = 1'b1;
                        end else begin
                            state_d = ST_IDLE;
                            tx_d = 1'b1;
                            busy_d = 1'b0;
                        end
                    end

                    default: begin
                        state_d = ST_IDLE;
                        tx_d = 1'b1;
                        busy_d = 1'b0;
                    end
                endcase
            end
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            state_q   <= ST_IDLE;
            acc_q     <= '0;
            bit_idx_q <= 3'd0;
            shifter_q <= 8'd0;
            tx_q      <= 1'b1;
            busy_q    <= 1'b0;
        end else begin
            state_q   <= state_d;
            acc_q     <= acc_d;
            bit_idx_q <= bit_idx_d;
            shifter_q <= shifter_d;
            tx_q      <= tx_d;
            busy_q    <= busy_d;
        end
    end

endmodule
