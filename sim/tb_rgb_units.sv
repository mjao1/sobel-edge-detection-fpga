`timescale 1ns / 1ps

module tb_rgb_units;

    logic clk_i;
    logic rst_i;
    logic clear_i;
    logic enable_i;
    logic [7:0] byte_i;
    logic byte_valid_i;
    logic rgb_valid_o;
    logic [7:0] r_o;
    logic [7:0] g_o;
    logic [7:0] b_o;
    logic [7:0] y_o;
    integer i;
    integer seen;
    integer seed;
    logic [7:0] r;
    logic [7:0] g;
    logic [7:0] b;
    logic [7:0] exp;

    pixel_asm u_pixel_asm (
        .clk_i(clk_i),
        .rst_i(rst_i),
        .clear_i(clear_i),
        .enable_i(enable_i),
        .byte_i(byte_i),
        .byte_valid_i(byte_valid_i),
        .rgb_valid_o(rgb_valid_o),
        .r_o(r_o),
        .g_o(g_o),
        .b_o(b_o)
    );

    gray_unit u_gray_unit (
        .r_i(r_o),
        .g_i(g_o),
        .b_i(b_o),
        .y_o(y_o)
    );

    initial begin
        clk_i = 1'b0;
        forever #5 clk_i = ~clk_i;
    end

    function automatic logic [7:0] gray_of(input logic [7:0] rr, input logic [7:0] gg, input logic [7:0] bb);
        gray_of = 8'(((16'd77 * {8'd0, rr}) + (16'd150 * {8'd0, gg}) + (16'd29 * {8'd0, bb})) >> 8);
    endfunction

    task automatic push_byte(input logic [7:0] value);
        begin
            byte_i = value;
            @(posedge clk_i);
            byte_valid_i = 1'b1;
            @(posedge clk_i);
            byte_valid_i = 1'b0;
            #1;
        end
    endtask

    task automatic check_pixel(input logic [7:0] rr, input logic [7:0] gg, input logic [7:0] bb);
        begin
            push_byte(rr);
            if (rgb_valid_o) begin
                $display("FAIL: rgb_valid after R");
                $finish(1);
            end
            push_byte(gg);
            if (rgb_valid_o) begin
                $display("FAIL: rgb_valid after G");
                $finish(1);
            end
            push_byte(bb);
            if (!rgb_valid_o || (r_o !== rr) || (g_o !== gg) || (b_o !== bb)) begin
                $display("FAIL: assembled %02h %02h %02h valid=%0d", r_o, g_o, b_o, rgb_valid_o);
                $finish(1);
            end
            exp = gray_of(rr, gg, bb);
            if (y_o !== exp) begin
                $display("FAIL: gray got=%0d exp=%0d rgb=%0d %0d %0d", y_o, exp, rr, gg, bb);
                $finish(1);
            end
            seen = seen + 1;
        end
    endtask

    initial begin
        seen = 0;
        rst_i = 1'b1;
        clear_i = 1'b0;
        enable_i = 1'b1;
        byte_i = 8'd0;
        byte_valid_i = 1'b0;
        repeat (4) @(posedge clk_i);
        rst_i = 1'b0;
        repeat (2) @(posedge clk_i);

        check_pixel(8'd0, 8'd0, 8'd0);
        check_pixel(8'd255, 8'd255, 8'd255);
        check_pixel(8'd255, 8'd0, 8'd0);
        check_pixel(8'd0, 8'd255, 8'd0);
        check_pixel(8'd0, 8'd0, 8'd255);
        check_pixel(8'd1, 8'd2, 8'd3);

        for (i = 0; i < 256; i = i + 1) begin
            check_pixel(i[7:0], i[7:0], i[7:0]);
        end

        seed = 32'h1234_5678;
        for (i = 0; i < 512; i = i + 1) begin
            seed = seed * 32'd1664525 + 32'd1013904223;
            r = seed[7:0];
            g = seed[15:8];
            b = seed[23:16];
            check_pixel(r, g, b);
        end

        push_byte(8'd9);
        push_byte(8'd8);
        clear_i = 1'b1;
        @(posedge clk_i);
        clear_i = 1'b0;
        check_pixel(8'd4, 8'd5, 8'd6);

        $display("RGB units pixels=%0d", seen);
        $display("PASS rgb units");
        $finish(0);
    end

    initial begin
        #2_000_000;
        $display("FAIL: rgb units timeout");
        $finish(1);
    end

endmodule
