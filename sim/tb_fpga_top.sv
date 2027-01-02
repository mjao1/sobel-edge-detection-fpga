`timescale 1ns / 1ps

module tb_fpga_top;

    localparam int unsigned CLK_HZ = 100_000_000;
    localparam int unsigned BAUD = 6_000_000;
    localparam real CLK_PERIOD = 10.0;
    localparam real BIT_NS = 1.0e9 / BAUD;

    logic clk_i;
    logic rst_i;
    logic uart_rx_i;
    logic uart_tx_o;

    integer width;
    integer height;
    integer threshold;
    integer nbytes;
    integer mismatches;
    integer i;
    integer si;
    integer ri;
    integer fd;
    integer scan_n;
    string img_path;
    string exp_path;

    logic [7:0] img_mem [0:1280*720*3-1];
    logic [7:0] exp_mem [0:1280*720-1];
    integer reject;
    logic [7:0] rx_byte;

    fpga_top #(
        .CLK_HZ(CLK_HZ),
        .BAUD(BAUD)
    ) dut (
        .clk_i(clk_i),
        .rst_i(rst_i),
        .uart_rx_i(uart_rx_i),
        .uart_tx_o(uart_tx_o)
    );

    initial begin
        clk_i = 1'b0;
        forever #(CLK_PERIOD / 2.0) clk_i = ~clk_i;
    end

    task automatic uart_send_byte(input logic [7:0] b);
        integer k;
        begin
            uart_rx_i = 1'b0;
            #(BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin
                uart_rx_i = b[k];
                #(BIT_NS);
            end
            uart_rx_i = 1'b1;
            #(BIT_NS);
        end
    endtask

    task automatic uart_recv_byte(output logic [7:0] b);
        integer k;
        integer wait_n;
        begin
            wait_n = 0;
            while (uart_tx_o !== 1'b0) begin
                @(posedge clk_i);
                wait_n = wait_n + 1;
                if (wait_n > 20_000_000) begin
                    $display("FAIL: timeout waiting for UART TX start bit");
                    $finish(1);
                end
            end
            #(BIT_NS / 2.0);
            if (uart_tx_o !== 1'b0) begin
                $display("FAIL: start bit not low at mid-bit");
                $finish(1);
            end
            for (k = 0; k < 8; k = k + 1) begin
                #(BIT_NS);
                b[k] = uart_tx_o;
            end
            #(BIT_NS);
            if (uart_tx_o !== 1'b1) begin
                $display("FAIL: stop bit not high");
                $finish(1);
            end
        end
    endtask

    task automatic load_mem(input string path, input bit is_exp);
        begin
            fd = $fopen(path, "r");
            if (fd == 0) begin
                $display("FAIL: cannot open %s", path);
                $finish(1);
            end
            for (i = 0; i < (is_exp ? nbytes : (nbytes * 3)); i = i + 1) begin
                if (is_exp) begin
                    scan_n = $fscanf(fd, "%h\n", exp_mem[i]);
                end else begin
                    scan_n = $fscanf(fd, "%h\n", img_mem[i]);
                end
                if (scan_n != 1) begin
                    $display("FAIL: short mem file %s at %0d", path, i);
                    $finish(1);
                end
            end
            $fclose(fd);
        end
    endtask

    initial begin
        if (!$value$plusargs("WIDTH=%d", width)) width = 17;
        if (!$value$plusargs("HEIGHT=%d", height)) height = 9;
        if (!$value$plusargs("THRESH=%d", threshold)) threshold = 40;
        if (!$value$plusargs("IMG=%s", img_path)) img_path = "sim/out/img.mem";
        if (!$value$plusargs("EXP=%s", exp_path)) exp_path = "sim/out/exp.mem";
        if (!$value$plusargs("REJECT=%d", reject)) reject = 0;

        nbytes = width * height;
        mismatches = 0;

        load_mem(img_path, 1'b0);
        load_mem(exp_path, 1'b1);

        rst_i = 1'b1;
        uart_rx_i = 1'b1;
        repeat (8) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (20) @(posedge clk_i);

        if (reject != 0) begin
            uart_send_byte(8'hA5);
            uart_send_byte(8'h01);
            uart_send_byte(8'h05);
            uart_send_byte(8'hD0);
            uart_send_byte(8'h02);
            uart_send_byte(8'd40);
            repeat (20000) @(posedge clk_i);
            if (uart_tx_o !== 1'b1) begin
                $display("FAIL: rejected header produced TX activity");
                $finish(1);
            end
            $display("REJECT: bad header produced no TX");
        end

        fork
            begin
                uart_send_byte(8'hA5);
                uart_send_byte(width[7:0]);
                uart_send_byte(width[15:8]);
                uart_send_byte(height[7:0]);
                uart_send_byte(height[15:8]);
                uart_send_byte(threshold[7:0]);
                for (si = 0; si < nbytes * 3; si = si + 1) begin
                    uart_send_byte(img_mem[si]);
                end
            end
            begin
                for (ri = 0; ri < nbytes; ri = ri + 1) begin
                    uart_recv_byte(rx_byte);
                    if (rx_byte !== exp_mem[ri]) begin
                        mismatches = mismatches + 1;
                        if (mismatches <= 8) begin
                            $display("MISMATCH idx=%0d got=%02h exp=%02h", ri, rx_byte, exp_mem[ri]);
                        end
                    end
                end
            end
        join

        $display("Mismatches: %0d", mismatches);
        if (mismatches != 0) begin
            $display("FAIL");
            $finish(1);
        end
        $display("PASS: %0dx%0d thresh=%0d bytes=%0d", width, height, threshold, nbytes);
        $finish(0);
    end

    initial begin
        #(BIT_NS * 20.0 * (6 + 4 * 1024 * 64));
        $display("FAIL: global timeout");
        $finish(1);
    end

endmodule
