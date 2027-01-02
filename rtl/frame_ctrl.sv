// Frame protocol FSM: hunt for sync, parse header, then stream W*H pixels.
// Payload pixels arrive already assembled. A bad stop bit still counts as a byte
// so the RGB triple stays aligned. Mid-frame idle of 500 ms returns to sync hunt
// and aborts the frame. One header byte that arrives while the result fifo drains
// is held for the next header.

module frame_ctrl #(
    parameter int unsigned MAX_WIDTH  = 1280,
    parameter int unsigned MAX_HEIGHT = 720,
    parameter int unsigned CLK_HZ     = 100_000_000,
    parameter int unsigned IDLE_MS    = 500,
    parameter int unsigned IDLE_CYCLES = 0
)(
    input  logic        clk_i,
    input  logic        rst_i,
    input  logic [7:0]  rx_data_i,
    input  logic        rx_valid_i,
    input  logic        rx_frame_err_i,
    input  logic        pixel_ready_i,
    input  logic        pix_valid_i,
    input  logic [7:0]  pix_data_i,
    input  logic        frame_done_i,

    output logic        pixel_valid_o,
    output logic [7:0]  pixel_data_o,
    output logic        frame_start_o,
    output logic [15:0] width_o,
    output logic [15:0] height_o,
    output logic [7:0]  threshold_o,
    output logic [31:0] pixel_total_o,
    output logic [31:0] pixel_total_m1_o,
    output logic        abort_o,
    output logic        payload_o
);

    localparam logic [7:0] SYNC_BYTE = 8'hA5;
    localparam int unsigned IDLE_LIMIT = (IDLE_CYCLES != 0) ? IDLE_CYCLES : ((CLK_HZ / 1000) * IDLE_MS);
    localparam int unsigned IDLE_W = $clog2(IDLE_LIMIT + 1);

    typedef enum logic [2:0] {
        ST_SYNC,
        ST_W_LO,
        ST_W_HI,
        ST_H_LO,
        ST_H_HI,
        ST_THRESH,
        ST_PIXELS,
        ST_WAIT_DONE
    } state_t;

    state_t state_q;
    logic [15:0] width_q;
    logic [15:0] height_q;
    logic [7:0] threshold_q;
    logic [31:0] pixel_cnt_q;
    (* use_dsp = "no" *) logic [31:0] pixel_total_q;
    (* use_dsp = "no" *) logic [31:0] pixel_total_m1_q;
    logic pixel_total_valid_q;
    logic pixel_total_phase_q;
    (* use_dsp = "no" *) logic [31:0] pixel_product;
    logic dims_ok;
    logic thresh_wait;
    logic [7:0] pixel_hold_q;
    logic pixel_hold_valid_q;
    logic [7:0] rx_hold_q;
    logic rx_hold_valid_q;
    logic [IDLE_W-1:0] idle_cnt_q;

    state_t state_d;
    logic [15:0] width_d;
    logic [15:0] height_d;
    logic [7:0] threshold_d;
    logic [31:0] pixel_cnt_d;
    logic [7:0] pixel_hold_d;
    logic pixel_hold_valid_d;
    logic [7:0] rx_hold_d;
    logic rx_hold_valid_d;
    logic [IDLE_W-1:0] idle_cnt_d;
    logic frame_start_d;
    logic abort_d;
    logic pixel_fire;
    logic rx_take;
    logic rx_event;
    logic mid_frame;
    logic idle_timeout;

    assign pixel_fire = pixel_hold_valid_q && pixel_ready_i;
    assign rx_event = rx_valid_i || rx_frame_err_i;
    assign mid_frame = (state_q != ST_SYNC) && (state_q != ST_WAIT_DONE);
    assign idle_timeout = mid_frame && (idle_cnt_q == IDLE_W'(IDLE_LIMIT));
    assign dims_ok = (width_q != 16'd0) && (width_q <= MAX_WIDTH[15:0]) &&
                     (height_q != 16'd0) && (height_q <= MAX_HEIGHT[15:0]);
    assign thresh_wait = (state_q == ST_THRESH) && dims_ok && !pixel_total_valid_q;
    assign rx_take = rx_hold_valid_q && (state_q != ST_WAIT_DONE) && !thresh_wait &&
                     (state_q != ST_PIXELS);
    assign payload_o = (state_q == ST_PIXELS);
    assign pixel_valid_o = pixel_hold_valid_q;
    assign pixel_data_o = pixel_hold_q;
    assign width_o = width_q;
    assign height_o = height_q;
    assign threshold_o = threshold_q;
    assign pixel_total_o = pixel_total_q;
    assign pixel_total_m1_o = pixel_total_m1_q;
    assign pixel_product = {16'd0, width_q} * {16'd0, height_q};

    always_comb begin
        state_d = state_q;
        width_d = width_q;
        height_d = height_q;
        threshold_d = threshold_q;
        pixel_cnt_d = pixel_cnt_q;
        pixel_hold_d = pixel_hold_q;
        pixel_hold_valid_d = pixel_hold_valid_q;
        rx_hold_d = rx_hold_q;
        rx_hold_valid_d = rx_hold_valid_q;
        idle_cnt_d = idle_cnt_q;
        frame_start_d = 1'b0;
        abort_d = 1'b0;

        if (pixel_fire) begin
            pixel_hold_valid_d = 1'b0;
        end

        if (rx_take) begin
            rx_hold_valid_d = 1'b0;
        end

        if (rx_valid_i && (state_q != ST_PIXELS) && (!rx_hold_valid_q || rx_take)) begin
            rx_hold_d = rx_data_i;
            rx_hold_valid_d = 1'b1;
        end

        if (rx_event || !mid_frame) begin
            idle_cnt_d = '0;
        end else if (idle_cnt_q != IDLE_W'(IDLE_LIMIT)) begin
            idle_cnt_d = idle_cnt_q + 1'b1;
        end

        case (state_q)
            ST_SYNC: begin
                if (rx_take && (rx_hold_q == SYNC_BYTE)) begin
                    state_d = ST_W_LO;
                end
            end

            ST_W_LO: begin
                if (rx_take) begin
                    width_d[7:0] = rx_hold_q;
                    state_d = ST_W_HI;
                end
            end

            ST_W_HI: begin
                if (rx_take) begin
                    width_d[15:8] = rx_hold_q;
                    state_d = ST_H_LO;
                end
            end

            ST_H_LO: begin
                if (rx_take) begin
                    height_d[7:0] = rx_hold_q;
                    state_d = ST_H_HI;
                end
            end

            ST_H_HI: begin
                if (rx_take) begin
                    height_d[15:8] = rx_hold_q;
                    state_d = ST_THRESH;
                end
            end

            ST_THRESH: begin
                if (rx_take) begin
                    threshold_d = rx_hold_q;
                    if (pixel_total_valid_q && dims_ok) begin
                        pixel_cnt_d = 32'd0;
                        frame_start_d = 1'b1;
                        state_d = ST_PIXELS;
                    end else begin
                        state_d = ST_SYNC;
                    end
                end
            end

            ST_PIXELS: begin
                if (pix_valid_i && pixel_total_valid_q && (!pixel_hold_valid_q || pixel_fire)) begin
                    pixel_hold_d = pix_data_i;
                    pixel_hold_valid_d = 1'b1;
                    if (pixel_cnt_q == pixel_total_m1_q) begin
                        state_d = ST_WAIT_DONE;
                    end else begin
                        pixel_cnt_d = pixel_cnt_q + 32'd1;
                    end
                end
            end

            ST_WAIT_DONE: begin
                if (frame_done_i && !pixel_hold_valid_q) begin
                    state_d = ST_SYNC;
                    idle_cnt_d = '0;
                end
            end

            default: state_d = ST_SYNC;
        endcase

        if (rx_frame_err_i && (state_q != ST_PIXELS) && (state_q != ST_SYNC) && (state_q != ST_WAIT_DONE)) begin
            state_d = ST_SYNC;
            pixel_hold_valid_d = 1'b0;
            rx_hold_valid_d = 1'b0;
            idle_cnt_d = '0;
            abort_d = 1'b1;
        end

        if (idle_timeout) begin
            state_d = ST_SYNC;
            pixel_hold_valid_d = 1'b0;
            rx_hold_valid_d = 1'b0;
            idle_cnt_d = '0;
            abort_d = 1'b1;
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            state_q            <= ST_SYNC;
            width_q            <= 16'd0;
            height_q           <= 16'd0;
            threshold_q        <= 8'd0;
            pixel_cnt_q        <= 32'd0;
            pixel_total_q      <= 32'd0;
            pixel_total_m1_q   <= 32'd0;
            pixel_total_valid_q <= 1'b0;
            pixel_total_phase_q <= 1'b0;
            pixel_hold_q       <= 8'd0;
            pixel_hold_valid_q <= 1'b0;
            rx_hold_q          <= 8'd0;
            rx_hold_valid_q    <= 1'b0;
            idle_cnt_q         <= '0;
            frame_start_o      <= 1'b0;
            abort_o            <= 1'b0;
        end else begin
            state_q            <= state_d;
            width_q            <= width_d;
            height_q           <= height_d;
            threshold_q        <= threshold_d;
            pixel_cnt_q        <= pixel_cnt_d;
            if (state_q == ST_SYNC) begin
                pixel_total_valid_q <= 1'b0;
                pixel_total_phase_q <= 1'b0;
            end else if ((state_q == ST_THRESH) && dims_ok && !pixel_total_valid_q) begin
                if (!pixel_total_phase_q) begin
                    pixel_total_q <= pixel_product;
                    pixel_total_phase_q <= 1'b1;
                end else begin
                    pixel_total_m1_q <= pixel_total_q - 32'd1;
                    pixel_total_valid_q <= 1'b1;
                end
            end
            pixel_hold_q       <= pixel_hold_d;
            pixel_hold_valid_q <= pixel_hold_valid_d;
            rx_hold_q          <= rx_hold_d;
            rx_hold_valid_q    <= rx_hold_valid_d;
            idle_cnt_q         <= idle_cnt_d;
            frame_start_o      <= frame_start_d;
            abort_o            <= abort_d;
        end
    end

endmodule
