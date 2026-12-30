// UART RX 8N1: 2-FF sync, 16x oversample, mid-bit sample, stop-bit check.
// Baud tick is a fractional NCO so 100 MHz / 3 Mbaud is exact on average.

module uart_rx #(
    parameter int unsigned CLK_HZ = 100_000_000,
    parameter int unsigned BAUD   = 3_000_000,
    parameter int unsigned OS     = 16
)(
    input  logic       clk_i,
    input  logic       rst_i,
    input  logic       rx_i,
    output logic [7:0] data_o,
    output logic       valid_o,
    output logic       frame_err_o
);

    localparam int unsigned TICK_HZ = BAUD * OS;
    localparam int unsigned ACC_W   = $clog2(CLK_HZ + TICK_HZ + 1);
    localparam int unsigned OS_MID  = OS / 2;
    localparam int unsigned OS_LAST = OS - 1;

    typedef enum logic [1:0] {
        ST_IDLE,
        ST_START,
        ST_DATA,
        ST_STOP
    } state_t;

    state_t state_q;
    logic [ACC_W-1:0] acc_q;
    logic [3:0] os_cnt_q;
    logic [2:0] bit_idx_q;
    logic [7:0] data_q;
    (* ASYNC_REG = "TRUE" *) logic rx_meta_q;
    (* ASYNC_REG = "TRUE" *) logic rx_sync_q;
    logic rx_prev_q;

    state_t state_d;
    logic [ACC_W-1:0] acc_d;
    logic [3:0] os_cnt_d;
    logic [2:0] bit_idx_d;
    logic [7:0] data_d;
    logic valid_o_d;
    logic frame_err_o_d;
    logic os_tick;
    logic start_detect;
    logic [ACC_W-1:0] acc_sum;

    assign acc_sum = acc_q + ACC_W'(TICK_HZ);
    assign os_tick = (state_q != ST_IDLE) && (acc_sum >= ACC_W'(CLK_HZ));
    assign start_detect = rx_prev_q & ~rx_sync_q;

    always_comb begin
        state_d = state_q;
        acc_d = acc_q;
        os_cnt_d = os_cnt_q;
        bit_idx_d = bit_idx_q;
        data_d = data_q;
        valid_o_d = 1'b0;
        frame_err_o_d = 1'b0;

        if (state_q == ST_IDLE) begin
            acc_d = '0;
            os_cnt_d = '0;
            if (start_detect) begin
                state_d = ST_START;
            end
        end else begin
            if (acc_sum >= ACC_W'(CLK_HZ)) begin
                acc_d = acc_sum - ACC_W'(CLK_HZ);
            end else begin
                acc_d = acc_sum;
            end

            if (os_tick) begin
                os_cnt_d = os_cnt_q + 4'd1;
                case (state_q)
                    ST_START: begin
                        if (os_cnt_q == 4'(OS_MID - 1)) begin
                            os_cnt_d = '0;
                            if (~rx_sync_q) begin
                                state_d = ST_DATA;
                                bit_idx_d = 3'd0;
                            end else begin
                                state_d = ST_IDLE;
                            end
                        end
                    end

                    ST_DATA: begin
                        if (os_cnt_q == 4'(OS_LAST)) begin
                            data_d[bit_idx_q] = rx_sync_q;
                            os_cnt_d = '0;
                            if (bit_idx_q == 3'd7) begin
                                state_d = ST_STOP;
                            end else begin
                                bit_idx_d = bit_idx_q + 3'd1;
                            end
                        end
                    end

                    ST_STOP: begin
                        if (os_cnt_q == 4'(OS_LAST)) begin
                            os_cnt_d = '0;
                            state_d = ST_IDLE;
                            if (rx_sync_q) begin
                                valid_o_d = 1'b1;
                            end else begin
                                frame_err_o_d = 1'b1;
                            end
                        end
                    end

                    default: state_d = ST_IDLE;
                endcase
            end
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            rx_meta_q <= 1'b1;
            rx_sync_q <= 1'b1;
            rx_prev_q <= 1'b1;
        end else begin
            rx_meta_q <= rx_i;
            rx_sync_q <= rx_meta_q;
            rx_prev_q <= rx_sync_q;
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            state_q     <= ST_IDLE;
            acc_q       <= '0;
            os_cnt_q    <= '0;
            bit_idx_q   <= 3'd0;
            data_q      <= 8'd0;
            data_o      <= 8'd0;
            valid_o     <= 1'b0;
            frame_err_o <= 1'b0;
        end else begin
            state_q     <= state_d;
            acc_q       <= acc_d;
            os_cnt_q    <= os_cnt_d;
            bit_idx_q   <= bit_idx_d;
            data_q      <= data_d;
            valid_o     <= valid_o_d;
            frame_err_o <= frame_err_o_d;
            if (valid_o_d || frame_err_o_d) begin
                data_o <= data_d;
            end
        end
    end

endmodule
