`timescale 1ns / 1ps

// The 8-entry fifo fills when TX is held off, then later frames wrap the pointers.

module tb_fifo_wrap;

    localparam real BIT_NS = 1000.0 / 6.0;
    localparam int FIFO_DEPTH = 8;

    logic clk_i;
    logic rst_i;
    logic uart_rx_i;
    logic uart_tx_o;
    logic [7:0] gold [0:63];
    integer fd;
    integer scan_n;
    integer i;
    integer frame;
    integer si;
    integer sent;
    integer ri;
    integer mism;
    logic [7:0] got;
    logic saw_full;
    logic [3:0] count_at_full;
    logic [3:0] prev_count;

    fpga_top #(
        .MAX_WIDTH(8),
        .MAX_HEIGHT(8),
        .FIFO_DEPTH(FIFO_DEPTH)
    ) dut (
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
            if (dut.fifo_full && (dut.fifo_count != FIFO_DEPTH[3:0])) begin
                $display("FAIL: full at count %0d", dut.fifo_count);
                $finish(1);
            end
            if (!dut.fifo_full && (dut.fifo_count == FIFO_DEPTH[3:0])) begin
                $display("FAIL: count reached depth without full");
                $finish(1);
            end
            if (dut.fifo_full && dut.u_fifo.wr_fire) begin
                $display("FAIL: write while fifo full");
                $finish(1);
            end
            if (dut.fifo_full && !saw_full) begin
                saw_full = 1'b1;
                count_at_full = dut.fifo_count;
                if (prev_count != FIFO_DEPTH[3:0] - 4'd1) begin
                    $display("FAIL: full rose after count %0d", prev_count);
                    $finish(1);
                end
            end
            prev_count = dut.fifo_count;
        end
    end

    task automatic send_byte(input logic [7:0] b);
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

    task automatic recv_byte(output logic [7:0] b);
        integer k;
        integer wait_n;
        begin
            wait_n = 0;
            while (uart_tx_o !== 1'b0) begin
                @(posedge clk_i);
                wait_n = wait_n + 1;
                if (wait_n > 5_000_000) begin
                    $display("FAIL: wrap timeout");
                    $finish(1);
                end
            end
            #(BIT_NS / 2.0);
            for (k = 0; k < 8; k = k + 1) begin
                #(BIT_NS);
                b[k] = uart_tx_o;
            end
            #(BIT_NS);
        end
    endtask

    task automatic send_header;
        begin
            send_byte(8'hA5);
            send_byte(8'd8);
            send_byte(8'd0);
            send_byte(8'd8);
            send_byte(8'd0);
            send_byte(8'd40);
        end
    endtask

    task automatic send_pixels;
        begin
            for (si = 0; si < 64; si = si + 1) begin
                send_byte((si % 8) < 4 ? 8'd20 : 8'd200);
                send_byte((si % 8) < 4 ? 8'd20 : 8'd200);
                send_byte((si % 8) < 4 ? 8'd20 : 8'd200);
            end
        end
    endtask

    task automatic send_pixels_until_full;
        begin
            sent = 0;
            while ((sent < 64) && !dut.fifo_full) begin
                send_byte((sent % 8) < 4 ? 8'd20 : 8'd200);
                send_byte((sent % 8) < 4 ? 8'd20 : 8'd200);
                send_byte((sent % 8) < 4 ? 8'd20 : 8'd200);
                sent = sent + 1;
            end
        end
    endtask

    task automatic send_frame;
        begin
            send_header;
            send_pixels;
        end
    endtask

    task automatic recv_frame;
        begin
            mism = 0;
            for (ri = 0; ri < 64; ri = ri + 1) begin
                recv_byte(got);
                if (got !== gold[ri]) begin
                    mism = mism + 1;
                end
            end
            $display("Mismatches: %0d", mism);
            if (mism != 0) begin
                $display("FAIL: wrap frame");
                $finish(1);
            end
        end
    endtask

    initial begin
        saw_full = 1'b0;
        count_at_full = '0;
        prev_count = '0;
        fd = $fopen("sim/out/proto_exp.mem", "r");
        if (fd == 0) begin
            $display("FAIL: cannot open wrap golden");
            $finish(1);
        end
        for (i = 0; i < 64; i = i + 1) begin
            scan_n = $fscanf(fd, "%h\n", gold[i]);
            if (scan_n != 1) begin
                $display("FAIL: short wrap golden");
                $finish(1);
            end
        end
        $fclose(fd);

        rst_i = 1'b1;
        uart_rx_i = 1'b1;
        repeat (8) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (20) @(posedge clk_i);

        force dut.tx_ready = 1'b0;
        send_header;
        send_pixels_until_full;
        wait (dut.fifo_full);
        @(posedge clk_i);
        #1;
        if (!saw_full || (count_at_full != FIFO_DEPTH[3:0]) || (dut.fifo_count != FIFO_DEPTH[3:0])) begin
            $display("FAIL: full rose at count %0d", count_at_full);
            $finish(1);
        end
        repeat (200) @(posedge clk_i);
        if (dut.fifo_count != FIFO_DEPTH[3:0] || !dut.fifo_full) begin
            $display("FAIL: fifo did not stay full");
            $finish(1);
        end
        if (dut.u_fifo.wr_ptr_q != 0) begin
            $display("FAIL: write pointer did not wrap wr=%0d", dut.u_fifo.wr_ptr_q);
            $finish(1);
        end
        release dut.tx_ready;
        fork
            begin
                while (sent < 64) begin
                    send_byte((sent % 8) < 4 ? 8'd20 : 8'd200);
                    send_byte((sent % 8) < 4 ? 8'd20 : 8'd200);
                    send_byte((sent % 8) < 4 ? 8'd20 : 8'd200);
                    sent = sent + 1;
                end
            end
            recv_frame;
        join
        if (dut.u_fifo.rd_ptr_q != 0) begin
            $display("FAIL: read pointer did not wrap");
            $finish(1);
        end

        for (frame = 0; frame < 2; frame = frame + 1) begin
            fork
                send_frame;
                recv_frame;
            join
        end
        $display("PASS fifo wrap");
        $finish(0);
    end

    initial begin
        #20_000_000;
        $display("FAIL: wrap global timeout");
        $finish(1);
    end

endmodule
