`timescale 1ns / 1ps

module tb_proto;

    localparam real BIT_NS = 1000.0 / 6.0;
    localparam int IDLE_CYCLES = 1600;

    logic clk_i;
    logic rst_i;
    logic uart_rx_i;
    logic uart_tx_o;
    integer rx_bytes;
    integer gfd;
    integer gscan;
    integer gi;
    logic [7:0] gold [0:63];

    fpga_top #(
        .IDLE_CYCLES(IDLE_CYCLES)
    ) dut (
        .clk_i(clk_i),
        .rst_i(rst_i),
        .uart_rx_i(uart_rx_i),
        .uart_tx_o(uart_tx_o)
    );

    initial rx_bytes = 0;
    always @(posedge clk_i) begin
        if (dut.rx_valid || dut.rx_frame_err) rx_bytes <= rx_bytes + 1;
    end

    initial begin
        clk_i = 1'b0;
        forever #5 clk_i = ~clk_i;
    end

    task automatic send_byte(input logic [7:0] b, input bit bad_stop);
        integer k;
        begin
            uart_rx_i = 1'b0;
            #(BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin
                uart_rx_i = b[k];
                #(BIT_NS);
            end
            uart_rx_i = bad_stop ? 1'b0 : 1'b1;
            #(BIT_NS);
            uart_rx_i = 1'b1;
            if (bad_stop) #(BIT_NS);
        end
    endtask

    task automatic send_header(input int w, input int h, input int t);
        begin
            send_byte(8'hA5, 0);
            send_byte(w[7:0], 0);
            send_byte(w[15:8], 0);
            send_byte(h[7:0], 0);
            send_byte(h[15:8], 0);
            send_byte(t[7:0], 0);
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
                    $display("FAIL: timeout waiting for TX");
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

    task automatic expect_idle(input int cycles);
        integer n;
        begin
            for (n = 0; n < cycles; n = n + 1) begin
                @(posedge clk_i);
                if (uart_tx_o !== 1'b1) begin
                    $display("FAIL: TX active after rejected header");
                    $finish(1);
                end
            end
        end
    endtask

    task automatic run_frame(input int w, input int h, input int t, input bit bad_pixel);
        integer si;
        integer ri;
        integer mism;
        logic [7:0] pix;
        logic [7:0] got;
        logic [7:0] exp;
        begin
            mism = 0;
            fork
                begin
                    send_header(w, h, t);
                    for (si = 0; si < w * h; si = si + 1) begin
                        pix = ((si % w) < (w / 2)) ? 8'd20 : 8'd200;
                        send_byte(pix, 0);
                        send_byte(pix, bad_pixel && (si == 3));
                        send_byte(pix, 0);
                    end
                end
                begin
                    for (ri = 0; ri < w * h; ri = ri + 1) begin
                        recv_byte(got);
                        if (got !== gold[ri]) begin
                            mism = mism + 1;
                            if (mism <= 4) begin
                                $display("MISMATCH idx=%0d got=%02h exp=%02h", ri, got, gold[ri]);
                            end
                        end
                    end
                end
            join
            if (mism != 0) begin
                $display("FAIL: frame mismatches %0d", mism);
                $finish(1);
            end
            $display("PASS frame %0dx%0d bad_pixel=%0d", w, h, bad_pixel);
        end
    endtask

    initial begin
        gfd = $fopen("sim/out/proto_exp.mem", "r");
        if (gfd == 0) begin
            $display("FAIL: cannot open proto golden");
            $finish(1);
        end
        for (gi = 0; gi < 64; gi = gi + 1) begin
            gscan = $fscanf(gfd, "%h\n", gold[gi]);
            if (gscan != 1) begin
                $display("FAIL: short proto golden");
                $finish(1);
            end
        end
        $fclose(gfd);

        rst_i = 1'b1;
        uart_rx_i = 1'b1;
        repeat (8) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (20) @(posedge clk_i);

        send_header(0, 8, 40);
        expect_idle(2000);
        send_header(8, 0, 40);
        expect_idle(2000);
        send_header(1281, 8, 40);
        expect_idle(2000);
        send_header(8, 721, 40);
        expect_idle(2000);
        $display("PASS rejects state %0d rx %0d", dut.u_frame_ctrl.state_q, rx_bytes);

        run_frame(8, 8, 40, 0);
        $display("after first frame state %0d pix %0d rx %0d", dut.u_frame_ctrl.state_q, dut.u_frame_ctrl.pixel_cnt_q, rx_bytes);
        $display("start bad frame state %0d", dut.u_frame_ctrl.state_q);
        run_frame(8, 8, 40, 1);
        $display("after bad frame state %0d", dut.u_frame_ctrl.state_q);
        run_frame(8, 8, 40, 0);

        send_header(8, 8, 40);
        force dut.tx_ready = 1'b0;
        for (gi = 0; gi < 48; gi = gi + 1) begin
            send_byte((gi % 8) < 4 ? 8'd20 : 8'd200, 0);
            send_byte((gi % 8) < 4 ? 8'd20 : 8'd200, 0);
            send_byte((gi % 8) < 4 ? 8'd20 : 8'd200, 0);
        end
        wait (dut.fifo_full);
        release dut.tx_ready;
        wait (uart_tx_o === 1'b0);
        wait (dut.frame_abort === 1'b1);
        if (uart_tx_o !== 1'b0) begin
            $display("FAIL: abort did not land mid TX byte");
            $finish(1);
        end
        @(posedge clk_i);
        repeat (2) @(posedge clk_i);
        if (uart_tx_o !== 1'b1) begin
            $display("FAIL: TX not idle after abort");
            $finish(1);
        end
        expect_idle(2000);
        wait (dut.u_frame_ctrl.state_q == 0);
        $display("PASS abort");
        run_frame(8, 8, 40, 0);
        $display("PASS proto");
        $finish(0);
    end

    initial begin
        #5_000_000;
        $display("FAIL: proto timeout state %0d count %0d pix %0d rx %0d", dut.u_frame_ctrl.state_q, dut.fifo_count, dut.u_frame_ctrl.pixel_cnt_q, rx_bytes);
        $finish(1);
    end

endmodule
