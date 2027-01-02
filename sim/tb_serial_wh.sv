`timescale 1ns / 1ps

// Real-timing RGB serial frame. Reports max fifo fill.

module tb_serial_wh;

    localparam real RX_BIT_NS = 1.0e9 / 6_000_000.0;
    localparam real TX_BIT_NS = 1.0e9 / 6_000_000.0;

    logic clk_i;
    logic rst_i;
    logic uart_rx_i;
    logic uart_tx_o;
    integer width;
    integer height;
    integer thresh;
    integer npix;
    integer i;
    integer mismatches;
    integer fd;
    integer scan_n;
    integer overall_max;
    integer interior_max;
    logic interior_seen;
    logic [7:0] img_mem [0:1280*720*3-1];
    logic [7:0] exp_mem [0:1280*720-1];
    logic [7:0] tx_byte;
    integer tx_count;
    string img_path;
    string exp_path;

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
            if ((dut.u_sobel_stream.out_y_q >= 16'd1) &&
                (dut.u_sobel_stream.out_y_q <= height[15:0] - 16'd2) &&
                (dut.u_sobel_stream.out_x_q >= 16'd1) &&
                (dut.u_sobel_stream.out_x_q <= width[15:0] - 16'd2)) begin
                interior_seen = 1'b1;
                if (dut.fifo_count > interior_max) begin
                    interior_max = dut.fifo_count;
                end
            end
            if (dut.u_sobel_stream.overflow_q || (dut.fifo_wr_en && dut.fifo_full)) begin
                $display("FAIL: fifo overflow");
                $finish(1);
            end
            if (dut.fifo_full && (dut.u_sobel_stream.pix_state_q == 4'd6) &&
                dut.u_sobel_stream.window_valid) begin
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
        if (!$value$plusargs("WIDTH=%d", width)) width = 3;
        if (!$value$plusargs("HEIGHT=%d", height)) height = 5;
        if (!$value$plusargs("THRESH=%d", thresh)) thresh = 40;
        if (!$value$plusargs("IMG=%s", img_path)) img_path = "sim/out/img_wh.mem";
        if (!$value$plusargs("EXP=%s", exp_path)) exp_path = "sim/out/exp_wh.mem";
        npix = width * height;
        overall_max = 0;
        interior_max = 0;
        interior_seen = 1'b0;
        mismatches = 0;

        fd = $fopen(img_path, "r");
        if (fd == 0) begin
            $display("FAIL: cannot open image");
            $finish(1);
        end
        for (i = 0; i < npix * 3; i = i + 1) begin
            scan_n = $fscanf(fd, "%h\n", img_mem[i]);
            if (scan_n != 1) begin
                $display("FAIL: short image at %0d", i);
                $finish(1);
            end
        end
        $fclose(fd);

        fd = $fopen(exp_path, "r");
        if (fd == 0) begin
            $display("FAIL: cannot open golden");
            $finish(1);
        end
        for (i = 0; i < npix; i = i + 1) begin
            scan_n = $fscanf(fd, "%h\n", exp_mem[i]);
            if (scan_n != 1) begin
                $display("FAIL: short golden at %0d", i);
                $finish(1);
            end
        end
        $fclose(fd);

        rst_i = 1'b1;
        uart_rx_i = 1'b1;
        repeat (8) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (20) @(posedge clk_i);

        fork
            begin
                send_byte(8'hA5);
                send_byte(width[7:0]);
                send_byte(width[15:8]);
                send_byte(height[7:0]);
                send_byte(height[15:8]);
                send_byte(thresh[7:0]);
                for (i = 0; i < npix * 3; i = i + 1) begin
                    send_byte(img_mem[i]);
                end
            end
            begin
                for (tx_count = 0; tx_count < npix; tx_count = tx_count + 1) begin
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
        $display("INTERIOR_MAX %0d", interior_max);
        $display("SERIAL %0dx%0d bytes=%0d", width, height, tx_count);
        if (mismatches != 0) begin
            $display("FAIL");
            $finish(1);
        end
        if ((width >= 3) && (height >= 3) && !interior_seen) begin
            $display("FAIL: interior window never observed");
            $finish(1);
        end
        $display("PASS: serial %0dx%0d", width, height);
        $finish(0);
    end

    initial begin
        #20_000_000_000;
        $display("FAIL: serial wh timeout");
        $finish(1);
    end

endmodule
