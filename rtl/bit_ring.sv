// 1-bit frame ring. Depth holds one 1280x720 result.
// RAM reads are synchronous. The array is not reset.
// rd_bit_q is written only by the RAM process.
// Writes land one cycle after they are accepted. A prefetch of that
// address forwards the staged bit, including the cycle the write lands.

module bit_ring #(
    parameter int unsigned DEPTH = 1280 * 720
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

    (* ram_style = "block" *) logic mem [0:DEPTH-1];
    logic [ADDR_W-1:0] wr_ptr_q;
    logic [ADDR_W-1:0] rd_ptr_q;
    logic [CNT_W-1:0]  count_q;
    logic rd_bit_q;
    logic out_valid_q;
    logic prefetch_q;
    logic wr_stage_en_q;
    logic [ADDR_W-1:0] wr_stage_addr_q;
    logic wr_stage_bit_q;

    logic wr_fire;
    logic rd_fire;
    logic [CNT_W-1:0] mem_count;
    logic start_prefetch;
    logic raw_hit;
    logic [ADDR_W-1:0] wr_ptr_d;
    logic [ADDR_W-1:0] rd_ptr_d;
    logic [CNT_W-1:0] count_d;
    logic out_valid_d;
    logic prefetch_d;
    logic wr_stage_en_d;
    logic [ADDR_W-1:0] wr_stage_addr_d;

    function automatic logic [ADDR_W-1:0] ptr_inc(input logic [ADDR_W-1:0] ptr);
        if (ptr == ADDR_W'(DEPTH - 1)) begin
            ptr_inc = '0;
        end else begin
            ptr_inc = ptr + 1'b1;
        end
    endfunction

    assign wr_fire = wr_en_i && !full_o;
    assign rd_fire = rd_en_i && out_valid_q;
    assign mem_count = count_q - CNT_W'(out_valid_q) - CNT_W'(prefetch_q);
    assign start_prefetch = (mem_count != '0) && !prefetch_q && (!out_valid_q || rd_fire);
    assign raw_hit = wr_stage_en_q && (wr_stage_addr_q == rd_ptr_q);
    assign full_o = (count_q == CNT_W'(DEPTH));
    assign empty_o = !out_valid_q;
    assign rd_bit_o = rd_bit_q;
    assign count_o = count_q;

    always_comb begin
        wr_ptr_d = wr_ptr_q;
        rd_ptr_d = rd_ptr_q;
        count_d = count_q;
        out_valid_d = out_valid_q;
        prefetch_d = 1'b0;
        wr_stage_en_d = 1'b0;
        wr_stage_addr_d = wr_stage_addr_q;

        if (clear_i) begin
            wr_ptr_d = '0;
            rd_ptr_d = '0;
            count_d = '0;
            out_valid_d = 1'b0;
            prefetch_d = 1'b0;
            wr_stage_en_d = 1'b0;
            wr_stage_addr_d = '0;
        end else begin
            if (wr_fire) begin
                wr_ptr_d = ptr_inc(wr_ptr_q);
                wr_stage_en_d = 1'b1;
                wr_stage_addr_d = wr_ptr_q;
            end
            if (start_prefetch) begin
                rd_ptr_d = ptr_inc(rd_ptr_q);
                prefetch_d = 1'b1;
                if (rd_fire) begin
                    out_valid_d = 1'b0;
                end
            end else if (rd_fire) begin
                out_valid_d = 1'b0;
            end
            if (prefetch_q) begin
                out_valid_d = 1'b1;
            end
            case ({wr_fire, rd_fire})
                2'b10: count_d = count_q + 1'b1;
                2'b01: count_d = count_q - 1'b1;
                default: count_d = count_q;
            endcase
        end
    end

    always_ff @(posedge clk_i) begin
        if (wr_stage_en_q && !clear_i) begin
            mem[wr_stage_addr_q] <= wr_stage_bit_q;
        end
        if (start_prefetch && !clear_i) begin
            if (raw_hit) begin
                rd_bit_q <= wr_stage_bit_q;
            end else begin
                rd_bit_q <= mem[rd_ptr_q];
            end
        end
    end

    always_ff @(posedge clk_i) begin
        if (wr_fire && !clear_i) begin
            wr_stage_bit_q <= wr_bit_i;
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_i || clear_i) begin
            wr_ptr_q        <= '0;
            rd_ptr_q        <= '0;
            count_q         <= '0;
            out_valid_q     <= 1'b0;
            prefetch_q      <= 1'b0;
            wr_stage_en_q   <= 1'b0;
            wr_stage_addr_q <= '0;
        end else begin
            wr_ptr_q        <= wr_ptr_d;
            rd_ptr_q        <= rd_ptr_d;
            count_q         <= count_d;
            out_valid_q     <= out_valid_d;
            prefetch_q      <= prefetch_d;
            wr_stage_en_q   <= wr_stage_en_d;
            wr_stage_addr_q <= wr_stage_addr_d;
        end
    end

endmodule
