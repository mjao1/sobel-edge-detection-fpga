// Nexys A7-100T top: UART RX, RGB assemble, grayscale, streaming Sobel, 2-entry result fifo, UART TX.

module fpga_top #(
    parameter int unsigned CLK_HZ     = 100_000_000,
    parameter int unsigned BAUD       = 6_000_000,
    parameter int unsigned TX_BAUD    = 6_000_000,
    parameter int unsigned MAX_WIDTH  = 1280,
    parameter int unsigned MAX_HEIGHT = 720,
    parameter int unsigned FIFO_DEPTH = 2,
    parameter int unsigned IDLE_MS    = 500,
    parameter int unsigned IDLE_CYCLES = 0
)(
    input  logic clk_i,
    input  logic rst_i,
    input  logic uart_rx_i,
    output logic uart_tx_o
);

    (* ASYNC_REG = "TRUE" *) logic rst_meta_q;
    (* ASYNC_REG = "TRUE" *) logic rst_sync_q;

    logic [7:0] rx_data;
    logic rx_valid;
    logic rx_frame_err;
    logic payload;
    logic rgb_valid;
    logic [7:0] rgb_r;
    logic [7:0] rgb_g;
    logic [7:0] rgb_b;
    logic [7:0] gray;

    logic pixel_valid;
    logic [7:0] pixel_data;
    logic pixel_ready;
    logic frame_start;
    logic [15:0] width;
    logic [15:0] height;
    logic [7:0] threshold;
    logic [31:0] pixel_total;
    logic [31:0] pixel_total_m1;
    logic frame_done;
    logic frame_done_q;
    logic frame_abort;
    logic sobel_out_valid;
    logic sobel_out_bit;
    logic fifo_full;
    logic fifo_empty;
    logic fifo_bit;
    logic fifo_wr_en;
    logic fifo_rd_en;
    logic [$clog2(FIFO_DEPTH+1)-1:0] fifo_count;

    logic tx_ready;
    logic [7:0] tx_data;

    uart_rx #(
        .CLK_HZ(CLK_HZ),
        .BAUD(BAUD)
    ) u_uart_rx (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .rx_i(uart_rx_i),
        .data_o(rx_data),
        .valid_o(rx_valid),
        .frame_err_o(rx_frame_err)
    );

    pixel_asm u_pixel_asm (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .clear_i(frame_abort || frame_start),
        .enable_i(payload),
        .byte_i(rx_data),
        .byte_valid_i(rx_valid || (rx_frame_err && payload)),
        .rgb_valid_o(rgb_valid),
        .r_o(rgb_r),
        .g_o(rgb_g),
        .b_o(rgb_b)
    );

    gray_unit u_gray_unit (
        .r_i(rgb_r),
        .g_i(rgb_g),
        .b_i(rgb_b),
        .y_o(gray)
    );

    frame_ctrl #(
        .MAX_WIDTH(MAX_WIDTH),
        .MAX_HEIGHT(MAX_HEIGHT),
        .CLK_HZ(CLK_HZ),
        .IDLE_MS(IDLE_MS),
        .IDLE_CYCLES(IDLE_CYCLES)
    ) u_frame_ctrl (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .rx_data_i(rx_data),
        .rx_valid_i(rx_valid),
        .rx_frame_err_i(rx_frame_err),
        .pixel_ready_i(pixel_ready),
        .pix_valid_i(rgb_valid),
        .pix_data_i(gray),
        .frame_done_i(frame_done_q && (fifo_count == '0)),
        .pixel_valid_o(pixel_valid),
        .pixel_data_o(pixel_data),
        .frame_start_o(frame_start),
        .width_o(width),
        .height_o(height),
        .threshold_o(threshold),
        .pixel_total_o(pixel_total),
        .pixel_total_m1_o(pixel_total_m1),
        .abort_o(frame_abort),
        .payload_o(payload)
    );

    sobel_stream #(
        .MAX_WIDTH(MAX_WIDTH)
    ) u_sobel_stream (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .frame_start_i(frame_start),
        .abort_i(frame_abort),
        .width_i(width),
        .height_i(height),
        .pixel_total_i(pixel_total),
        .pixel_total_m1_i(pixel_total_m1),
        .threshold_i(threshold),
        .pixel_valid_i(pixel_valid),
        .pixel_i(pixel_data),
        .out_ready_i(!fifo_full),
        .pixel_ready_o(pixel_ready),
        .out_valid_o(sobel_out_valid),
        .out_bit_o(sobel_out_bit),
        .frame_done_o(frame_done)
    );

    assign fifo_wr_en = sobel_out_valid && !fifo_full;

    bit_fifo #(
        .DEPTH(FIFO_DEPTH)
    ) u_fifo (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .clear_i(frame_abort),
        .wr_en_i(fifo_wr_en),
        .wr_bit_i(sobel_out_bit),
        .rd_en_i(fifo_rd_en),
        .rd_bit_o(fifo_bit),
        .full_o(fifo_full),
        .empty_o(fifo_empty),
        .count_o(fifo_count)
    );

    assign fifo_rd_en = tx_ready && !fifo_empty && !frame_abort;
    assign tx_data = fifo_bit ? 8'hFF : 8'h00;

    uart_tx #(
        .CLK_HZ(CLK_HZ),
        .BAUD(TX_BAUD)
    ) u_uart_tx (
        .clk_i(clk_i),
        .rst_i(rst_sync_q || frame_abort),
        .data_i(tx_data),
        .start_i(fifo_rd_en),
        .tx_o(uart_tx_o),
        .ready_o(tx_ready)
    );

    always_ff @(posedge clk_i) begin
        rst_meta_q <= rst_i;
        rst_sync_q <= rst_meta_q;
    end

`ifndef SYNTHESIS
    always @(posedge clk_i) begin
        if (!rst_sync_q && u_sobel_stream.overflow_q) begin
            $fatal(1, "sobel overflow");
        end
        if (!rst_sync_q && (fifo_count > FIFO_DEPTH[$clog2(FIFO_DEPTH+1)-1:0])) begin
            $fatal(1, "fifo overflow");
        end
    end
`endif

    always_ff @(posedge clk_i) begin
        if (rst_sync_q || frame_start || frame_abort) begin
            frame_done_q <= 1'b0;
        end else if (frame_done) begin
            frame_done_q <= 1'b1;
        end
    end

endmodule

