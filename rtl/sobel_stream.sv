// Streaming Sobel: 2 line buffers, 3x3 window, |Gx|+|Gy|, borders 0x00.

module sobel_stream #(
    parameter int unsigned MAX_WIDTH = 1280
)(
    input  logic        clk_i,
    input  logic        rst_i,
    input  logic        frame_start_i,
    input  logic        abort_i,
    input  logic [15:0] width_i,
    input  logic [15:0] height_i,
    input  logic [31:0] pixel_total_i,
    input  logic [31:0] pixel_total_m1_i,
    input  logic [7:0]  threshold_i,
    input  logic        pixel_valid_i,
    input  logic [7:0]  pixel_i,
    input  logic        out_ready_i,

    output logic        pixel_ready_o,
    output logic        out_valid_o,
    output logic        out_bit_o,
    output logic        frame_done_o,
    output logic        overflow_o
);

    localparam int unsigned ADDR_W = $clog2(MAX_WIDTH);

    typedef enum logic [3:0] {
        ST_IDLE,
        ST_READ,
        ST_PIPE,
        ST_GRAD,
        ST_ABS,
        ST_MAG,
        ST_STORE
    } pix_state_t;

    pix_state_t pix_state_q;
    logic [15:0] width_q;
    logic [15:0] height_q;
    logic [7:0] threshold_q;
    logic frame_active_q;

    logic [ADDR_W-1:0] x_q;
    logic [15:0] y_q;
    logic [7:0] pixel_q;

    (* ram_style = "block" *) logic [7:0] line_buf_0 [0:MAX_WIDTH-1];
    (* ram_style = "block" *) logic [7:0] line_buf_1 [0:MAX_WIDTH-1];
    logic [7:0] lb0_rdata_q;
    logic [7:0] lb1_rdata_q;
    logic [7:0] lb0_pipe_q;
    logic [7:0] lb1_pipe_q;

    logic [7:0] p12_q, p13_q;
    logic [7:0] p22_q, p23_q;
    logic [7:0] p32_q, p33_q;

    logic [9:0] gx_pos_q, gx_neg_q, gy_pos_q, gy_neg_q;
    logic signed [11:0] gx_q, gy_q;
    logic [11:0] abs_gx_q, abs_gy_q;
    logic [11:0] mag_q;

    logic result_valid_q;
    logic result_bit_q;
    logic [15:0] result_x_q;
    logic [15:0] result_y_q;

    logic [15:0] out_x_q;
    logic [15:0] out_y_q;
    logic [31:0] out_cnt_q;
    (* use_dsp = "no" *) logic [31:0] pixel_total_q;
    (* use_dsp = "no" *) logic [31:0] pixel_total_m1_q;
    logic more_pixels_q;
    logic last_pixel_q;
    logic is_border_q;
    logic result_match_q;

    pix_state_t pix_state_d;
    logic [ADDR_W-1:0] x_d;
    logic [15:0] y_d;
    logic [7:0] pixel_d;
    logic frame_active_d;
    logic result_valid_d;
    logic result_bit_d;
    logic [15:0] result_x_d;
    logic [15:0] result_y_d;
    logic [15:0] out_x_d;
    logic [15:0] out_y_d;
    logic [31:0] out_cnt_d;
    logic more_pixels_d;
    logic last_pixel_d;
    logic is_border_d;
    logic result_match_d;
    logic frame_done_d;
    logic out_valid;
    logic out_bit;
    logic overflow_d;

    logic pixel_accept;
    logic out_fire;
    logic out_can_emit;
    logic window_valid;
    logic [15:0] center_x;
    logic [15:0] center_y;
    logic edge_bit;
    logic lb_we;

    assign pixel_ready_o = frame_active_q && (pix_state_q == ST_IDLE) && !result_valid_q;
    assign pixel_accept = pixel_valid_i && pixel_ready_o;
    assign lb_we = (pix_state_q == ST_PIPE);

    assign center_x = 16'(x_q) - 16'd1;
    assign center_y = y_q - 16'd1;
    assign window_valid = (x_q >= ADDR_W'(2)) && (y_q >= 16'd2);
    assign edge_bit = (mag_q > {4'd0, threshold_q});

    assign out_can_emit = frame_active_q && more_pixels_q && (is_border_q || result_match_q);
    assign out_fire = out_can_emit && out_ready_i;
    assign out_valid_o = out_valid;
    assign out_bit_o = out_bit;

    always_comb begin
        pix_state_d = pix_state_q;
        x_d = x_q;
        y_d = y_q;
        pixel_d = pixel_q;
        frame_active_d = frame_active_q;
        result_valid_d = result_valid_q;
        result_bit_d = result_bit_q;
        result_x_d = result_x_q;
        result_y_d = result_y_q;
        out_x_d = out_x_q;
        out_y_d = out_y_q;
        out_cnt_d = out_cnt_q;
        more_pixels_d = more_pixels_q;
        last_pixel_d = last_pixel_q;
        is_border_d = is_border_q;
        result_match_d = result_match_q;
        frame_done_d = 1'b0;
        overflow_d = overflow_o;
        out_valid = 1'b0;
        out_bit = 1'b0;

        if (abort_i) begin
            pix_state_d = ST_IDLE;
            frame_active_d = 1'b0;
            result_valid_d = 1'b0;
            x_d = '0;
            y_d = 16'd0;
            out_x_d = 16'd0;
            out_y_d = 16'd0;
            out_cnt_d = 32'd0;
            more_pixels_d = 1'b0;
            last_pixel_d = 1'b0;
            is_border_d = 1'b0;
            result_match_d = 1'b0;
        end else if (frame_start_i) begin
            pix_state_d = ST_IDLE;
            x_d = '0;
            y_d = 16'd0;
            frame_active_d = 1'b1;
            result_valid_d = 1'b0;
            out_x_d = 16'd0;
            out_y_d = 16'd0;
            out_cnt_d = 32'd0;
            more_pixels_d = 1'b1;
            last_pixel_d = (pixel_total_m1_i == 32'd0);
            is_border_d = 1'b1;
            result_match_d = 1'b0;
        end else if (frame_active_q) begin
            case (pix_state_q)
                ST_IDLE: begin
                    if (pixel_accept) begin
                        pixel_d = pixel_i;
                        pix_state_d = ST_READ;
                    end
                end
                ST_READ: pix_state_d = ST_PIPE;
                ST_PIPE: pix_state_d = ST_GRAD;
                ST_GRAD: pix_state_d = ST_ABS;
                ST_ABS: pix_state_d = ST_MAG;
                ST_MAG: pix_state_d = ST_STORE;
                ST_STORE: begin
                    pix_state_d = ST_IDLE;
                    if (x_q == ADDR_W'(width_q - 16'd1)) begin
                        x_d = '0;
                        y_d = y_q + 16'd1;
                    end else begin
                        x_d = x_q + 1'b1;
                    end
                end
                default: pix_state_d = ST_IDLE;
            endcase

            if (out_can_emit) begin
                out_valid = 1'b1;
                out_bit = !is_border_q && result_bit_q;
            end

            if (out_valid && !out_ready_i) begin
                overflow_d = 1'b1;
            end

            if (out_fire) begin
                if (!is_border_q) begin
                    result_valid_d = 1'b0;
                end
                if (last_pixel_q) begin
                    frame_active_d = 1'b0;
                    frame_done_d = 1'b1;
                    out_cnt_d = 32'd0;
                    out_x_d = 16'd0;
                    out_y_d = 16'd0;
                    more_pixels_d = 1'b0;
                    last_pixel_d = 1'b0;
                    is_border_d = 1'b0;
                    result_match_d = 1'b0;
                end else begin
                    out_cnt_d = out_cnt_q + 32'd1;
                    if (out_x_q == width_q - 16'd1) begin
                        out_x_d = 16'd0;
                        out_y_d = out_y_q + 16'd1;
                    end else begin
                        out_x_d = out_x_q + 16'd1;
                    end
                end
            end

            if (frame_active_d) begin
                more_pixels_d = (out_cnt_d < pixel_total_q);
                last_pixel_d = (out_cnt_d == pixel_total_m1_q);
                is_border_d = (out_x_d == 16'd0) || (out_y_d == 16'd0)
                           || (out_x_d == width_q - 16'd1) || (out_y_d == height_q - 16'd1);
                result_match_d = result_valid_d && (result_x_d == out_x_d) && (result_y_d == out_y_d);
            end

            if ((pix_state_q == ST_STORE) && window_valid) begin
                if (result_valid_d) begin
                    overflow_d = 1'b1;
                end else begin
                    result_valid_d = 1'b1;
                    result_bit_d = edge_bit;
                    result_x_d = center_x;
                    result_y_d = center_y;
                end
            end
        end
    end

    always_ff @(posedge clk_i) begin
        lb0_rdata_q <= line_buf_0[x_q];
        lb1_rdata_q <= line_buf_1[x_q];
        lb0_pipe_q <= lb0_rdata_q;
        lb1_pipe_q <= lb1_rdata_q;
        if (lb_we) begin
            line_buf_1[x_q] <= lb0_pipe_q;
            line_buf_0[x_q] <= pixel_q;
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            pix_state_q    <= ST_IDLE;
            width_q        <= 16'd0;
            height_q       <= 16'd0;
            threshold_q    <= 8'd0;
            frame_active_q <= 1'b0;
            x_q            <= '0;
            y_q            <= 16'd0;
            pixel_q        <= 8'd0;
            p12_q          <= 8'd0;
            p13_q          <= 8'd0;
            p22_q          <= 8'd0;
            p23_q          <= 8'd0;
            p32_q          <= 8'd0;
            p33_q          <= 8'd0;
            gx_pos_q       <= 10'd0;
            gx_neg_q       <= 10'd0;
            gy_pos_q       <= 10'd0;
            gy_neg_q       <= 10'd0;
            gx_q           <= 12'sd0;
            gy_q           <= 12'sd0;
            abs_gx_q       <= 12'd0;
            abs_gy_q       <= 12'd0;
            mag_q          <= 12'd0;
            result_valid_q <= 1'b0;
            result_bit_q   <= 1'b0;
            result_x_q     <= 16'd0;
            result_y_q     <= 16'd0;
            out_x_q        <= 16'd0;
            out_y_q        <= 16'd0;
            out_cnt_q      <= 32'd0;
            pixel_total_q  <= 32'd0;
            pixel_total_m1_q <= 32'd0;
            more_pixels_q  <= 1'b0;
            last_pixel_q   <= 1'b0;
            is_border_q    <= 1'b0;
            result_match_q <= 1'b0;
            frame_done_o   <= 1'b0;
            overflow_o     <= 1'b0;
        end else begin
            pix_state_q    <= pix_state_d;
            x_q            <= x_d;
            y_q            <= y_d;
            pixel_q        <= pixel_d;
            frame_active_q <= frame_active_d;
            result_valid_q <= result_valid_d;
            result_bit_q   <= result_bit_d;
            result_x_q     <= result_x_d;
            result_y_q     <= result_y_d;
            out_x_q        <= out_x_d;
            out_y_q        <= out_y_d;
            out_cnt_q      <= out_cnt_d;
            more_pixels_q  <= more_pixels_d;
            last_pixel_q   <= last_pixel_d;
            is_border_q    <= is_border_d;
            result_match_q <= result_match_d;
            frame_done_o   <= frame_done_d;
            overflow_o     <= overflow_d;

            if (frame_start_i) begin
                width_q       <= width_i;
                height_q      <= height_i;
                threshold_q   <= threshold_i;
                pixel_total_q <= pixel_total_i;
                pixel_total_m1_q <= pixel_total_m1_i;
                overflow_o    <= 1'b0;
            end

            if (pix_state_q == ST_PIPE) begin
                gx_pos_q <= {2'd0, lb1_pipe_q} + {1'd0, lb0_pipe_q, 1'b0} + {2'd0, pixel_q};
                gx_neg_q <= {2'd0, p12_q} + {1'd0, p22_q, 1'b0} + {2'd0, p32_q};
                gy_pos_q <= {2'd0, p32_q} + {1'd0, p33_q, 1'b0} + {2'd0, pixel_q};
                gy_neg_q <= {2'd0, p12_q} + {1'd0, p13_q, 1'b0} + {2'd0, lb1_pipe_q};
                p12_q <= p13_q;
                p13_q <= lb1_pipe_q;
                p22_q <= p23_q;
                p23_q <= lb0_pipe_q;
                p32_q <= p33_q;
                p33_q <= pixel_q;
            end

            if (frame_start_i || abort_i) begin
                p12_q <= 8'd0;
                p13_q <= 8'd0;
                p22_q <= 8'd0;
                p23_q <= 8'd0;
                p32_q <= 8'd0;
                p33_q <= 8'd0;
            end

            if (pix_state_q == ST_GRAD) begin
                gx_q <= $signed({2'b00, gx_pos_q}) - $signed({2'b00, gx_neg_q});
                gy_q <= $signed({2'b00, gy_pos_q}) - $signed({2'b00, gy_neg_q});
            end

            if (pix_state_q == ST_ABS) begin
                abs_gx_q <= gx_q[11] ? 12'(-gx_q) : 12'(gx_q);
                abs_gy_q <= gy_q[11] ? 12'(-gy_q) : 12'(gy_q);
            end

            if (pix_state_q == ST_MAG) begin
                mag_q <= abs_gx_q + abs_gy_q;
            end
        end
    end

endmodule
