// Nexys A7-100T top: UART RX, streaming Sobel, UART TX.

module fpga_top #(
    parameter int unsigned CLK_HZ    = 100_000_000,
    parameter int unsigned BAUD      = 3_000_000,
    parameter int unsigned MAX_WIDTH = 1024,
    parameter int unsigned FIFO_DEPTH = 2048
)(
    input  logic clk_i,
    input  logic rst_i,
    input  logic uart_rx_i,
    output logic uart_tx_o
);

    logic rst_meta_q;
    logic rst_sync_q;

    logic [7:0] rx_data;
    logic rx_valid;
    logic rx_frame_err;
    logic rx_ready;

    logic pixel_valid;
    logic [7:0] pixel_data;
    logic pixel_ready;
    logic frame_start;
    logic [15:0] width;
    logic [15:0] height;
    logic [7:0] threshold;
    logic frame_done;

    logic sobel_out_valid;
    logic [7:0] sobel_out_data;
    logic fifo_full;
    logic fifo_empty;
    logic [7:0] fifo_rd_data;
    logic fifo_wr_en;
    logic fifo_rd_en;

    logic tx_busy;
    logic tx_start;
    logic [7:0] tx_data_q;
    logic tx_start_q;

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

    frame_ctrl #(
        .MAX_WIDTH(MAX_WIDTH)
    ) u_frame_ctrl (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .rx_data_i(rx_data),
        .rx_valid_i(rx_valid),
        .pixel_ready_i(pixel_ready),
        .frame_done_i(frame_done),
        .pixel_valid_o(pixel_valid),
        .pixel_data_o(pixel_data),
        .frame_start_o(frame_start),
        .width_o(width),
        .height_o(height),
        .threshold_o(threshold),
        .rx_ready_o(rx_ready)
    );

    sobel_stream #(
        .MAX_WIDTH(MAX_WIDTH)
    ) u_sobel_stream (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .frame_start_i(frame_start),
        .width_i(width),
        .height_i(height),
        .threshold_i(threshold),
        .pixel_valid_i(pixel_valid),
        .pixel_i(pixel_data),
        .out_ready_i(!fifo_full),
        .pixel_ready_o(pixel_ready),
        .out_valid_o(sobel_out_valid),
        .out_data_o(sobel_out_data),
        .frame_done_o(frame_done)
    );

    assign fifo_wr_en = sobel_out_valid && !fifo_full;

    sync_fifo #(
        .WIDTH(8),
        .DEPTH(FIFO_DEPTH)
    ) u_fifo (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .wr_en_i(fifo_wr_en),
        .wr_data_i(sobel_out_data),
        .rd_en_i(fifo_rd_en),
        .rd_data_o(fifo_rd_data),
        .full_o(fifo_full),
        .empty_o(fifo_empty)
    );

    assign fifo_rd_en = !fifo_empty && !tx_busy && !tx_start_q;
    assign tx_start = tx_start_q;

    uart_tx #(
        .CLK_HZ(CLK_HZ),
        .BAUD(BAUD)
    ) u_uart_tx (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .data_i(tx_data_q),
        .start_i(tx_start),
        .tx_o(uart_tx_o),
        .busy_o(tx_busy)
    );

    always_ff @(posedge clk_i) begin
        rst_meta_q <= rst_i;
        rst_sync_q <= rst_meta_q;
    end

    always_ff @(posedge clk_i) begin
        if (rst_sync_q) begin
            tx_data_q  <= 8'd0;
            tx_start_q <= 1'b0;
        end else begin
            tx_start_q <= 1'b0;
            if (fifo_rd_en) begin
                tx_data_q  <= fifo_rd_data;
                tx_start_q <= 1'b1;
            end
        end
    end

endmodule
