`timescale 1ns / 1ps

// RING_DEPTH 64 equals one 8x8 frame, so later frames reuse wrapped addresses.

module tb_ring_wrap;

    localparam real BIT_NS = 1000.0 / 3.0;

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
    integer ri;
    integer mism;
    logic [7:0] got;

    fpga_top #(
        .RING_DEPTH(64)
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

    initial begin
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

        for (frame = 0; frame < 3; frame = frame + 1) begin
            mism = 0;
            fork
                begin
                    send_byte(8'hA5);
                    send_byte(8'd8);
                    send_byte(8'd0);
                    send_byte(8'd8);
                    send_byte(8'd0);
                    send_byte(8'd40);
                    for (si = 0; si < 64; si = si + 1) begin
                        send_byte((si % 8) < 4 ? 8'd20 : 8'd200);
                    end
                end
                begin
                    for (ri = 0; ri < 64; ri = ri + 1) begin
                        recv_byte(got);
                        if (got !== gold[ri]) begin
                            mism = mism + 1;
                        end
                    end
                end
            join
            $display("Mismatches: %0d", mism);
            if (mism != 0) begin
                $display("FAIL: wrap frame %0d", frame);
                $finish(1);
            end
        end
        $display("PASS wrap");
        $finish(0);
    end

    initial begin
        #20_000_000;
        $display("FAIL: wrap global timeout");
        $finish(1);
    end

endmodule
