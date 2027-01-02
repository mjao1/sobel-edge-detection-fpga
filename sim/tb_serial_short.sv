`timescale 1ns / 1ps

// 1280x8 frame with bit-serial RX at 6,000,000 baud and zero inter-byte gap.
// TX runs at 6,000,000 baud. Each pixel is three RGB bytes.
// overall_max is the highest fifo count in the frame.
// rx_peak is the highest fifo count after the first-row backpressure phase ends.
// That phase starts at frame_start and ends once every first-row result has
// been written and fifo_full is low. Later samples, including later stalls, count.
// interior_max is the highest fifo count while the output pixel is inside
// (1,1) through (WIDTH-2, HEIGHT-2). interior_drained_max is the same window
// after the startup drain. The enforced bound is <= 2 after the startup drain.

module tb_serial_short;

    localparam int WIDTH = 1280;
    localparam int HEIGHT = 8;
    localparam int NPIX = WIDTH * HEIGHT;
    localparam int THRESH = 40;
    localparam real RX_BIT_NS = 1.0e9 / 6_000_000.0;
    localparam real TX_BIT_NS = 1.0e9 / 6_000_000.0;

    logic clk_i;
    logic rst_i;
    logic uart_rx_i;
    logic uart_tx_o;
    integer i;
    integer mismatches;
    integer fd;
    integer scan_n;
    logic [7:0] exp_mem [0:NPIX-1];
    logic [7:0] tx_byte;
    integer tx_count;
    integer overall_max;
    integer rx_peak;
    integer interior_max;
    integer interior_drained_max;
    logic interior_drained;
    logic start_phase_done;
    integer start_writes;

    fpga_top dut (
        .clk_i(clk_i),
        .rst_i(rst_i),
        .uart_rx_i(uart_rx_i),
        .uart_tx_o(uart_tx_o)
    );

    initial begin
        clk_i = 1'b0;
        forever #5 clk_i = ~clk_i;
    end

    always @(posedge clk_i) begin
        if (!rst_i) begin
            if (dut.fifo_count > overall_max) begin
                overall_max = dut.fifo_count;
            end
            if (dut.frame_start) begin
                start_phase_done = 1'b0;
                start_writes = 0;
            end
            if (!start_phase_done && dut.fifo_wr_en) begin
                start_writes = start_writes + 1;
            end
            if (!start_phase_done && (start_writes >= WIDTH) && !dut.fifo_full) begin
                start_phase_done = 1'b1;
            end
            if (start_phase_done && (dut.fifo_count > rx_peak)) begin
                rx_peak = dut.fifo_count;
            end
            if ((dut.u_sobel_stream.out_y_q >= 16'd1) &&
                (dut.u_sobel_stream.out_y_q <= HEIGHT[15:0] - 16'd2) &&
                (dut.u_sobel_stream.out_x_q >= 16'd1) &&
                (dut.u_sobel_stream.out_x_q <= WIDTH[15:0] - 16'd2)) begin
                if (dut.fifo_count > interior_max) begin
                    interior_max = dut.fifo_count;
                end
                if (!interior_drained && (dut.fifo_count <= 2)) begin
                    interior_drained = 1'b1;
                end
                if (interior_drained && (dut.fifo_count > interior_drained_max)) begin
                    interior_drained_max = dut.fifo_count;
                end
            end
            if (dut.u_sobel_stream.overflow_q || (dut.fifo_wr_en && dut.fifo_full)) begin
                $display("FAIL: fifo overflow");
                $finish(1);
            end
            if (dut.fifo_full && (dut.u_sobel_stream.pix_state_q == 4'd6) &&
                dut.u_sobel_stream.window_valid && !dut.u_sobel_stream.is_border_q) begin
                $display("FAIL: interior result arrived while fifo full");
                $finish(1);
            end
        end
    end

    task automatic send_byte(input logic [7:0] b);
        integer k;
        begin
            uart_rx_i = 1'b0;
            #(RX_BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin
                uart_rx_i = b[k];
                #(RX_BIT_NS);
            end
            uart_rx_i = 1'b1;
            #(RX_BIT_NS);
        end
    endtask

    task automatic recv_byte(output logic [7:0] b);
        integer k;
        integer wait_n;
        begin
            wait_n = 0;
            while (uart_tx_o !== 1'b0) begin
                @(posedge clk_i);
                wait_n = wait_n + 1;
                if (wait_n > 20_000_000) begin
                    $display("FAIL: serial tx timeout");
                    $finish(1);
                end
            end
            #(TX_BIT_NS / 2.0);
            for (k = 0; k < 8; k = k + 1) begin
                #(TX_BIT_NS);
                b[k] = uart_tx_o;
            end
            #(TX_BIT_NS);
        end
    endtask

    initial begin
        overall_max = 0;
        rx_peak = 0;
        interior_max = 0;
        interior_drained_max = 0;
        interior_drained = 1'b0;
        start_phase_done = 1'b0;
        start_writes = 0;
        fd = $fopen("sim/out/exp_1280x8.mem", "r");
        if (fd == 0) begin
            $display("FAIL: cannot open golden");
            $finish(1);
        end
        for (i = 0; i < NPIX; i = i + 1) begin
            scan_n = $fscanf(fd, "%h\n", exp_mem[i]);
            if (scan_n != 1) begin
                $display("FAIL: short golden at %0d", i);
                $finish(1);
            end
        end
        $fclose(fd);

        mismatches = 0;
        rst_i = 1'b1;
        uart_rx_i = 1'b1;
        repeat (8) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (20) @(posedge clk_i);

        fork
            begin
                send_byte(8'hA5);
                send_byte(WIDTH[7:0]);
                send_byte(WIDTH[15:8]);
                send_byte(HEIGHT[7:0]);
                send_byte(HEIGHT[15:8]);
                send_byte(THRESH[7:0]);
                for (i = 0; i < NPIX; i = i + 1) begin
                    send_byte(((i % WIDTH) < (WIDTH / 2)) ? 8'd20 : 8'd200);
                    send_byte(((i % WIDTH) < (WIDTH / 2)) ? 8'd20 : 8'd200);
                    send_byte(((i % WIDTH) < (WIDTH / 2)) ? 8'd20 : 8'd200);
                end
            end
            begin
                for (tx_count = 0; tx_count < NPIX; tx_count = tx_count + 1) begin
                    recv_byte(tx_byte);
                    if (tx_byte !== exp_mem[tx_count]) begin
                        mismatches = mismatches + 1;
                        if (mismatches <= 8) begin
                            $display("MISMATCH idx=%0d got=%02h exp=%02h", tx_count, tx_byte, exp_mem[tx_count]);
                        end
                    end
                end
            end
        join

        $display("Mismatches: %0d", mismatches);
        $display("OVERALL_MAX %0d", overall_max);
        $display("RX_PEAK %0d", rx_peak);
        $display("INTERIOR_MAX %0d", interior_max);
        $display("INTERIOR_DRAINED_MAX %0d", interior_drained_max);
        $display("SERIAL bytes=%0d", tx_count);
        if (mismatches != 0) begin
            $display("FAIL");
            $finish(1);
        end
        if (!start_phase_done) begin
            $display("FAIL: first-row backpressure phase did not end");
            $finish(1);
        end
        if (!interior_drained) begin
            $display("FAIL: interior fifo did not drain");
            $finish(1);
        end
        if (interior_drained_max > 2) begin
            $display("FAIL: interior fifo fill %0d after the startup drain", interior_drained_max);
            $finish(1);
        end
        $display("PASS: serial short frame");
        $finish(0);
    end

    initial begin
        #120_000_000;
        $display("FAIL: serial short timeout");
        $finish(1);
    end

endmodule
