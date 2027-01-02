`timescale 1ns / 1ps

// Full 1280x720 fast path. RX bytes are injected without serial gaps.
// TX runs faster than 6 Mbaud so the frame finishes in Icarus.
// Serial 6 Mbaud checks stay in tb_fpga_top.

module tb_full_frame;

    localparam int WIDTH = 1280;
    localparam int HEIGHT = 720;
    localparam int NPIX = WIDTH * HEIGHT;
    localparam int THRESH = 40;

    logic clk_i;
    logic rst_i;
    logic uart_rx_i;
    logic uart_tx_o;
    logic [7:0] force_data;
    logic force_valid;
    integer i;
    integer mismatches;
    integer fd;
    integer scan_n;
    logic [7:0] exp_mem [0:NPIX-1];
    logic [7:0] tx_byte;
    integer tx_count;

    fpga_top #(
        .TX_BAUD(10_000_000)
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

    initial begin
        force_valid = 1'b0;
        force_data = 8'd0;
        force dut.u_uart_rx.data_o = force_data;
        force dut.u_uart_rx.valid_o = force_valid;
        force dut.u_uart_rx.frame_err_o = 1'b0;
    end

    task automatic push_byte(input logic [7:0] b);
        begin
            force_data = b;
            @(posedge clk_i);
            force_valid = 1'b1;
            @(posedge clk_i);
            force_valid = 1'b0;
            repeat (6) @(posedge clk_i);
        end
    endtask

    initial begin
        fd = $fopen("sim/out/exp_1280x720.mem", "r");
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
        tx_count = 0;
        rst_i = 1'b1;
        uart_rx_i = 1'b1;
        repeat (8) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (8) @(posedge clk_i);

        fork
            begin
                push_byte(8'hA5);
                push_byte(WIDTH[7:0]);
                push_byte(WIDTH[15:8]);
                push_byte(HEIGHT[7:0]);
                push_byte(HEIGHT[15:8]);
                push_byte(THRESH[7:0]);
                push_byte(8'd20);
                push_byte(8'd20);
                push_byte(8'd20);
                for (i = 1; i < NPIX; i = i + 1) begin
                    while (dut.fifo_full) @(posedge clk_i);
                    push_byte(((i % WIDTH) < (WIDTH / 2)) ? 8'd20 : 8'd200);
                    push_byte(((i % WIDTH) < (WIDTH / 2)) ? 8'd20 : 8'd200);
                    push_byte(((i % WIDTH) < (WIDTH / 2)) ? 8'd20 : 8'd200);
                end
            end
            begin
                while (tx_count < NPIX) begin
                    @(posedge clk_i);
                    if (dut.u_sobel_stream.overflow_q || (dut.fifo_wr_en && dut.fifo_full)) begin
                        $display("FAIL: overflow or write while full");
                        $finish(1);
                    end
                    if (dut.frame_start && !dut.u_frame_ctrl.pixel_total_valid_q) begin
                        $display("FAIL: frame start before pixel total valid");
                        $finish(1);
                    end
                    if (dut.pixel_valid && !dut.u_frame_ctrl.pixel_total_valid_q) begin
                        $display("FAIL: pixel accepted before pixel total valid");
                        $finish(1);
                    end
                    if (dut.fifo_rd_en) begin
                        tx_byte = dut.tx_data;
                        if (tx_byte !== exp_mem[tx_count]) begin
                            mismatches = mismatches + 1;
                            if (mismatches <= 8) begin
                                $display("MISMATCH idx=%0d got=%02h exp=%02h", tx_count, tx_byte, exp_mem[tx_count]);
                            end
                        end
                        tx_count = tx_count + 1;
                    end
                end
            end
        join

        $display("Mismatches: %0d", mismatches);
        $display("FULLFRAME bytes=%0d", tx_count);
        if (mismatches != 0) begin
            $display("FAIL");
            $finish(1);
        end
        $display("PASS: full frame");
        $finish(0);
    end

    initial begin
        #20_000_000_000;
        $display("FAIL: full frame timeout");
        $finish(1);
    end

endmodule
