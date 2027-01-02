// 2-entry by 1-bit result fifo. Storage is registers, not block RAM.
// The head bit is visible while the fifo is not empty.

module bit_fifo #(
    parameter int unsigned DEPTH = 2
)(
    input  logic clk_i,
    input  logic rst_i,
    input  logic clear_i,
    input  logic wr_en_i,
    input  logic wr_bit_i,
    input  logic rd_en_i,
    output logic rd_bit_o,
    output logic full_o,
    output logic empty_o,
    output logic [$clog2(DEPTH+1)-1:0] count_o
);

    localparam int unsigned ADDR_W = $clog2(DEPTH);
    localparam int unsigned CNT_W  = $clog2(DEPTH + 1);

    (* ram_style = "registers" *) logic mem [0:DEPTH-1];
    logic [ADDR_W-1:0] wr_ptr_q;
    logic [ADDR_W-1:0] rd_ptr_q;
    logic [CNT_W-1:0]  count_q;

    logic wr_fire;
    logic rd_fire;
    logic [ADDR_W-1:0] wr_ptr_d;
    logic [ADDR_W-1:0] rd_ptr_d;
    logic [CNT_W-1:0]  count_d;

    function automatic logic [ADDR_W-1:0] ptr_inc(input logic [ADDR_W-1:0] ptr);
        if (ptr == ADDR_W'(DEPTH - 1)) begin
            ptr_inc = '0;
        end else begin
            ptr_inc = ptr + 1'b1;
        end
    endfunction

    assign wr_fire = wr_en_i && !full_o;
    assign rd_fire = rd_en_i && !empty_o;
    assign full_o = (count_q == CNT_W'(DEPTH));
    assign empty_o = (count_q == '0);
    assign rd_bit_o = mem[rd_ptr_q];
    assign count_o = count_q;

    always_comb begin
        wr_ptr_d = wr_ptr_q;
        rd_ptr_d = rd_ptr_q;
        count_d = count_q;

        if (clear_i) begin
            wr_ptr_d = '0;
            rd_ptr_d = '0;
            count_d = '0;
        end else begin
            if (wr_fire) begin
                wr_ptr_d = ptr_inc(wr_ptr_q);
            end
            if (rd_fire) begin
                rd_ptr_d = ptr_inc(rd_ptr_q);
            end
            case ({wr_fire, rd_fire})
                2'b10: count_d = count_q + 1'b1;
                2'b01: count_d = count_q - 1'b1;
                default: count_d = count_q;
            endcase
        end
    end

    always_ff @(posedge clk_i) begin
        if (wr_fire && !clear_i) begin
            mem[wr_ptr_q] <= wr_bit_i;
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i || clear_i) begin
            wr_ptr_q <= '0;
            rd_ptr_q <= '0;
            count_q  <= '0;
        end else begin
            wr_ptr_q <= wr_ptr_d;
            rd_ptr_q <= rd_ptr_d;
            count_q  <= count_d;
        end
    end

endmodule
