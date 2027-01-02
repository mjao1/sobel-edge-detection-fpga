// Integer luma: Y = (77*R + 150*G + 29*B) >> 8.

module gray_unit (
    input  logic [7:0] r_i,
    input  logic [7:0] g_i,
    input  logic [7:0] b_i,
    output logic [7:0] y_o
);

    assign y_o = 8'(((16'd77 * {8'd0, r_i}) + (16'd150 * {8'd0, g_i}) + (16'd29 * {8'd0, b_i})) >> 8);

endmodule
