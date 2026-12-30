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
    input  logic [7:0]  threshold_i,
    input  logic        pixel_valid_i,
    input  logic [7:0]  pixel_i,
    input  logic        out_ready_i,

    output logic        pixel_ready_o,
    output logic        out_valid_o,
    output logic [7:0]  out_data_o,
    output logic        frame_done_o,
    output logic        overflow_o
);

    localparam int unsigned ADDR_W = $clog2(MAX_WIDTH);

    typedef enum logic [1:0] {
        ST_IDLE,
        ST_READ,
        ST_PROC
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

    logic [7:0] p12_q, p13_q;
    logic [7:0] p22_q, p23_q;
    logic [7:0] p32_q, p33_q;

    logic result_valid_q;
    logic [7:0] result_data_q;
    logic [15:0] result_x_q;
    logic [15:0] result_y_q;

    logic [15:0] out_x_q;
    logic [15:0] out_y_q;
    logic [31:0] out_cnt_q;
    logic [31:0] pixel_total;

    pix_state_t pix_state_d;
    logic [ADDR_W-1:0] x_d;
    logic [15:0] y_d;
    logic [7:0] pixel_d;
    logic frame_active_d;
    logic result_valid_d;
    logic [7:0] result_data_d;
    logic [15:0] result_x_d;
    logic [15:0] result_y_d;
    logic [15:0] out_x_d;
    logic [15:0] out_y_d;
    logic [31:0] out_cnt_d;
    logic frame_done_d;
    logic out_valid;
    logic [7:0] out_data;
    logic overflow_d;

    logic pixel_accept;
    logic out_fire;
    logic out_is_border;
    logic out_can_emit;
    logic window_valid;
    logic [15:0] center_x;
    logic [15:0] center_y;
    logic [7:0] n11, n12, n13;
    logic [7:0] n21, n23;
    logic [7:0] n31, n32, n33;
    logic signed [11:0] gx;
    logic signed [11:0] gy;
    logic [11:0] abs_gx;
    logic [11:0] abs_gy;
    logic [11:0] mag;
    logic [7:0] edge_pix;
    logic lb_we;
    logic result_we;

    assign pixel_total = {16'd0, width_q} * {16'd0, height_q};
    assign pixel_ready_o = frame_active_q && (pix_state_q == ST_IDLE) && !result_valid_q;
    assign pixel_accept = pixel_valid_i && pixel_ready_o;
    assign lb_we = (pix_state_q == ST_PROC);

    assign n11 = p12_q;
    assign n12 = p13_q;
    assign n13 = lb1_rdata_q;
    assign n21 = p22_q;
    assign n23 = lb0_rdata_q;
    assign n31 = p32_q;
    assign n32 = p33_q;
    assign n33 = pixel_q;

    assign center_x = 16'(x_q) - 16'd1;
    assign center_y = y_q - 16'd1;
    assign window_valid = (x_q >= ADDR_W'(2)) && (y_q >= 16'd2);

    assign gx = $signed({4'd0, n13}) + $signed({3'd0, n23, 1'b0}) + $signed({4'd0, n33})
              - $signed({4'd0, n11}) - $signed({3'd0, n21, 1'b0}) - $signed({4'd0, n31});
    assign gy = $signed({4'd0, n31}) + $signed({3'd0, n32, 1'b0}) + $signed({4'd0, n33})
              - $signed({4'd0, n11}) - $signed({3'd0, n12, 1'b0}) - $signed({4'd0, n13});
    assign abs_gx = gx[11] ? 12'(-gx) : 12'(gx);
    assign abs_gy = gy[11] ? 12'(-gy) : 12'(gy);
    assign mag = abs_gx + abs_gy;
    assign edge_pix = (mag > {4'd0, threshold_q}) ? 8'hFF : 8'h00;
    assign result_we = (pix_state_q == ST_PROC) && window_valid;

    assign out_is_border = (out_x_q == 16'd0) || (out_y_q == 16'd0)
                        || (out_x_q == width_q - 16'd1) || (out_y_q == height_q - 16'd1);
    assign out_can_emit = frame_active_q && (out_cnt_q < pixel_total)
                       && (out_is_border || (result_valid_q && (result_x_q == out_x_q) && (result_y_q == out_y_q)));
    assign out_fire = out_can_emit && out_ready_i;
    assign out_valid_o = out_valid;
    assign out_data_o = out_data;

    always_comb begin
        pix_state_d = pix_state_q;
        x_d = x_q;
        y_d = y_q;
        pixel_d = pixel_q;
        frame_active_d = frame_active_q;
        result_valid_d = result_valid_q;
        result_data_d = result_data_q;
        result_x_d = result_x_q;
        result_y_d = result_y_q;
        out_x_d = out_x_q;
        out_y_d = out_y_q;
        out_cnt_d = out_cnt_q;
        frame_done_d = 1'b0;
        overflow_d = overflow_o;
        out_valid = 1'b0;
        out_data = 8'h00;

        if (abort_i) begin
            pix_state_d = ST_IDLE;
            frame_active_d = 1'b0;
            result_valid_d = 1'b0;
            x_d = '0;
            y_d = 16'd0;
            out_x_d = 16'd0;
            out_y_d = 16'd0;
            out_cnt_d = 32'd0;
        end else if (frame_start_i) begin
            pix_state_d = ST_IDLE;
            x_d = '0;
            y_d = 16'd0;
            frame_active_d = 1'b1;
            result_valid_d = 1'b0;
            out_x_d = 16'd0;
            out_y_d = 16'd0;
            out_cnt_d = 32'd0;
        end else if (frame_active_q) begin
            case (pix_state_q)
                ST_IDLE: begin
                    if (pixel_accept) begin
                        pixel_d = pixel_i;
                        pix_state_d = ST_READ;
                    end
                end

                ST_READ: begin
                    pix_state_d = ST_PROC;
                end

                ST_PROC: begin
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
                out_data = out_is_border ? 8'h00 : result_data_q;
            end

            if (out_valid && !out_ready_i) begin
                overflow_d = 1'b1;
            end

            if (out_fire) begin
                if (!out_is_border) begin
                    result_valid_d = 1'b0;
                end
                if (out_cnt_q == pixel_total - 32'd1) begin
                    frame_active_d = 1'b0;
                    frame_done_d = 1'b1;
                    out_cnt_d = 32'd0;
                    out_x_d = 16'd0;
                    out_y_d = 16'd0;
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

            if (result_we) begin
                if (result_valid_d) begin
                    overflow_d = 1'b1;
                end else begin
                    result_valid_d = 1'b1;
                    result_data_d = edge_pix;
                    result_x_d = center_x;
                    result_y_d = center_y;
                end
            end
        end
    end

    always_ff @(posedge clk_i) begin
        lb0_rdata_q <= line_buf_0[x_q];
        lb1_rdata_q <= line_buf_1[x_q];
        if (lb_we) begin
            line_buf_1[x_q] <= lb0_rdata_q;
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
            result_valid_q <= 1'b0;
            result_data_q  <= 8'd0;
            result_x_q     <= 16'd0;
            result_y_q     <= 16'd0;
            out_x_q        <= 16'd0;
            out_y_q        <= 16'd0;
            out_cnt_q      <= 32'd0;
            frame_done_o   <= 1'b0;
            overflow_o     <= 1'b0;
        end else begin
            pix_state_q    <= pix_state_d;
            x_q            <= x_d;
            y_q            <= y_d;
            pixel_q        <= pixel_d;
            frame_active_q <= frame_active_d;
            result_valid_q <= result_valid_d;
            result_data_q  <= result_data_d;
            result_x_q     <= result_x_d;
            result_y_q     <= result_y_d;
            out_x_q        <= out_x_d;
            out_y_q        <= out_y_d;
            out_cnt_q      <= out_cnt_d;
            frame_done_o   <= frame_done_d;
            overflow_o     <= overflow_d;

            if (frame_start_i) begin
                width_q     <= width_i;
                height_q    <= height_i;
                threshold_q <= threshold_i;
                p12_q       <= 8'd0;
                p13_q       <= 8'd0;
                p22_q       <= 8'd0;
                p23_q       <= 8'd0;
                p32_q       <= 8'd0;
                p33_q       <= 8'd0;
                overflow_o  <= 1'b0;
            end

            if (pix_state_q == ST_PROC) begin
                p12_q <= p13_q;
                p13_q <= lb1_rdata_q;
                p22_q <= p23_q;
                p23_q <= lb0_rdata_q;
                p32_q <= p33_q;
                p33_q <= pixel_q;
            end
        end
    end

endmodule
