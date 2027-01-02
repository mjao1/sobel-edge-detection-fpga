// Collect three UART bytes into one RGB pixel. clear_i drops a partial triple.

module pixel_asm (
    input  logic       clk_i,
    input  logic       rst_i,
    input  logic       clear_i,
    input  logic       enable_i,
    input  logic [7:0] byte_i,
    input  logic       byte_valid_i,

    output logic       rgb_valid_o,
    output logic [7:0] r_o,
    output logic [7:0] g_o,
    output logic [7:0] b_o
);

    logic [1:0] byte_cnt_q;
    logic [7:0] r_q;
    logic [7:0] g_q;
    logic [7:0] b_q;
    logic [1:0] byte_cnt_d;
    logic [7:0] r_d;
    logic [7:0] g_d;
    logic [7:0] b_d;
    logic       rgb_valid_d;
    logic       take;

    assign take = enable_i && byte_valid_i;
    assign r_o = r_q;
    assign g_o = g_q;
    assign b_o = b_q;

    always_comb begin
        byte_cnt_d = byte_cnt_q;
        r_d = r_q;
        g_d = g_q;
        b_d = b_q;
        rgb_valid_d = 1'b0;

        if (clear_i) begin
            byte_cnt_d = 2'd0;
        end else if (take) begin
            case (byte_cnt_q)
                2'd0: begin
                    r_d = byte_i;
                    byte_cnt_d = 2'd1;
                end
                2'd1: begin
                    g_d = byte_i;
                    byte_cnt_d = 2'd2;
                end
                default: begin
                    b_d = byte_i;
                    rgb_valid_d = 1'b1;
                    byte_cnt_d = 2'd0;
                end
            endcase
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i) begin
            byte_cnt_q  <= 2'd0;
            r_q         <= 8'd0;
            g_q         <= 8'd0;
            b_q         <= 8'd0;
            rgb_valid_o <= 1'b0;
        end else begin
            byte_cnt_q  <= byte_cnt_d;
            r_q         <= r_d;
            g_q         <= g_d;
            b_q         <= b_d;
            rgb_valid_o <= rgb_valid_d;
        end
    end

endmodule
