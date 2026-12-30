// Nexys A7-100T top: UART RX, streaming Sobel, 1-bit result ring, UART TX.

module fpga_top #(
    parameter int unsigned CLK_HZ     = 100_000_000,
    parameter int unsigned BAUD       = 3_000_000,
    parameter int unsigned TX_BAUD    = 3_022_500,
    parameter int unsigned MAX_WIDTH  = 1280,
    parameter int unsigned MAX_HEIGHT = 720,
    parameter int unsigned RING_DEPTH = MAX_WIDTH * MAX_HEIGHT,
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
    logic sobel_overflow;
    logic ring_full;
    logic ring_empty;
    logic ring_bit;
    logic ring_wr_en;
    logic ring_rd_en;
    logic [$clog2(RING_DEPTH+1)-1:0] ring_count;

    logic tx_ready;
    logic tx_start;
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
        .frame_done_i(frame_done_q && (ring_count == '0)),
        .pixel_valid_o(pixel_valid),
        .pixel_data_o(pixel_data),
        .frame_start_o(frame_start),
        .width_o(width),
        .height_o(height),
        .threshold_o(threshold),
        .pixel_total_o(pixel_total),
        .pixel_total_m1_o(pixel_total_m1),
        .abort_o(frame_abort)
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
        .out_ready_i(!ring_full),
        .pixel_ready_o(pixel_ready),
        .out_valid_o(sobel_out_valid),
        .out_bit_o(sobel_out_bit),
        .frame_done_o(frame_done),
        .overflow_o(sobel_overflow)
    );

    assign ring_wr_en = sobel_out_valid && !ring_full;

    generate
        if (RING_DEPTH < (MAX_WIDTH * MAX_HEIGHT)) begin : g_ring_depth_check
            initial begin
                $fatal(1, "RING_DEPTH must be at least MAX_WIDTH*MAX_HEIGHT");
            end
        end
    endgenerate

    bit_ring #(
        .DEPTH(RING_DEPTH)
    ) u_ring (
        .clk_i(clk_i),
        .rst_i(rst_sync_q),
        .clear_i(frame_abort),
        .wr_en_i(ring_wr_en),
        .wr_bit_i(sobel_out_bit),
        .rd_en_i(ring_rd_en),
        .rd_bit_o(ring_bit),
        .full_o(ring_full),
        .empty_o(ring_empty),
        .count_o(ring_count)
    );

    assign ring_rd_en = tx_ready && !ring_empty && !frame_abort;
    assign tx_start = ring_rd_en;
    assign tx_data = ring_bit ? 8'hFF : 8'h00;

    uart_tx #(
        .CLK_HZ(CLK_HZ),
        .BAUD(TX_BAUD)
    ) u_uart_tx (
        .clk_i(clk_i),
        .rst_i(rst_sync_q || frame_abort),
        .data_i(tx_data),
        .start_i(tx_start),
        .tx_o(uart_tx_o),
        .ready_o(tx_ready)
    );

    always_ff @(posedge clk_i) begin
        rst_meta_q <= rst_i;
        rst_sync_q <= rst_meta_q;
    end

`ifndef SYNTHESIS
    always @(posedge clk_i) begin
        if (!rst_sync_q && sobel_overflow) begin
            $fatal(1, "sobel overflow");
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

