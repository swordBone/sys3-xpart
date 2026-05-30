`include "core_struct.vh"
module Cache #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 64,
    parameter integer BANK_NUM   = 4,
    parameter integer CAPACITY   = 1024
) (
    input                     clk,
    input                     rst,
    input   CorePack::addr_t  addr_cpu,
    input   CorePack::data_t  wdata_cpu,
    input                     wen_cpu,
    input   CorePack::mask_t  wmask_cpu,
    input                     ren_cpu,
    output  CorePack::data_t  rdata_cpu,
    output                    hit_cpu,
    output                    ren_mem,
    output                    wen_mem,

    output    CorePack::addr_t   raddr_out,
    output    CorePack::addr_t   waddr_out,
    output    CorePack::data_t   wdata_out,
    output    CorePack::mask_t   wmask_out,
    input     CorePack::data_t   rdata_in,
    input                        wvalid_in,
    input                        rvalid_in,
    input                        switch_mode        
); 
    import CorePack::*;

    addr_t raddr_mem, waddr_mem;
    data_t wdata_mem, rdata_mem;
    mask_t wmask_mem;
    logic wvalid_mem, rvalid_mem;

    assign raddr_out = raddr_mem;
    assign waddr_out = waddr_mem;
    assign wdata_out = wdata_mem;
    assign wmask_out = wmask_mem;
    assign rdata_mem = rdata_in;
    assign rvalid_mem = rvalid_in;
    assign wvalid_mem = wvalid_in;

    localparam BYTE_NUM = DATA_WIDTH / 8;  // 8
    localparam LINE_NUM = CAPACITY / 2 / (BANK_NUM * BYTE_NUM);  // 16
    localparam GRANU_LEN = $clog2(BYTE_NUM);  // 3
    localparam GRANU_BEGIN = 0;
    localparam GRANU_END = GRANU_BEGIN + GRANU_LEN - 1;  // 2
    localparam OFFSET_LEN = $clog2(BANK_NUM);  // 2
    localparam OFFSET_BEGIN = GRANU_END + 1;  // 3
    localparam OFFSET_END = OFFSET_BEGIN + OFFSET_LEN - 1;  // 4
    localparam INDEX_LEN = $clog2(LINE_NUM);  // 4
    localparam INDEX_BEGIN = OFFSET_END + 1;    // 5 
    localparam INDEX_END = INDEX_BEGIN + INDEX_LEN - 1;  // 8
    localparam TAG_BEGIN = INDEX_END + 1;  // 9
    localparam TAG_END = ADDR_WIDTH - 1;   // 63
    localparam TAG_LEN = ADDR_WIDTH - TAG_BEGIN;  // 55

    typedef logic [TAG_LEN-1:0] tag_t;
    typedef logic [INDEX_LEN-1:0] index_t;
    typedef logic [OFFSET_LEN-1:0] offset_t;

    function automatic addr_t make_bank_addr(
        input addr_t   base_addr,
        input offset_t bank
    );
        return {base_addr[ADDR_WIDTH-1:OFFSET_END+1], bank, {GRANU_LEN{1'b0}}};
    endfunction

    addr_t addr_wb, addr_cache, addr_rd;
    data_t data_rd;
    logic busy_wb, need_wb, miss_cache, set_cache, busy_rd, wen_rd, set_rd, finish_rd;
    logic [BANK_NUM*DATA_WIDTH-1:0] data_wb;

    CacheBank #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_NUM  (BANK_NUM),
        .CAPACITY  (CAPACITY)
    ) cache_bank (
        .clk      (clk),
        .rst      (rst),
        .addr_cpu (addr_cpu),
        .wdata_cpu(wdata_cpu),
        .wen_cpu  (wen_cpu),
        .wmask_cpu(wmask_cpu),
        .ren_cpu  (ren_cpu),
        .rdata_cpu(rdata_cpu),
        .hit_cpu  (hit_cpu),

        .addr_wb(addr_wb),
        .data_wb(data_wb),
        .busy_wb(busy_wb),
        .need_wb(need_wb),

        .addr_cache(addr_cache),
        .miss_cache(miss_cache),
        .set_cache (set_cache),

        .busy_rd  (busy_rd),
        .addr_rd  (addr_rd),
        .data_rd  (data_rd),
        .wen_rd   (wen_rd),
        .set_rd   (set_rd),
        .finish_rd(finish_rd),
        .switch_mode(switch_mode)
    );

    addr_t addr_mem;
    data_t data_mem;
    offset_t bank_index;
    logic finish_wb;

    CacheWriteBuffer #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .BANK_NUM  (BANK_NUM)
    ) cache_write_buffer (
        .clk       (clk),
        .rst       (rst),
        .addr_wb   (addr_wb),
        .data_wb   (data_wb),
        .busy_wb   (busy_wb),
        .need_wb   (need_wb),
        .miss_cache(miss_cache),

        .addr_mem  (addr_mem),
        .data_mem  (data_mem),
        .bank_index(bank_index),
        .finish_wb (finish_wb)
    );



    // fill your code
    typedef enum logic [1:0]{
        IDLE,
        READ,
        WRITE
    } state_t;

    logic [1:0] count;//四个bank
    addr_t miss_addr_q;
    logic  miss_set_q;
    logic  miss_need_wb_q;

    state_t current_state, next_state;

    always_comb begin
        next_state = current_state;
        raddr_mem  = miss_addr_q;
        ren_mem    = 1'b0;
        wen_mem    = 1'b0;
        busy_rd    = 1'b0;
        set_rd     = miss_set_q;
        wen_rd     = 1'b0;
        finish_rd  = 1'b0;
        finish_wb  = 1'b0;
        bank_index = count;

        case(current_state)
            IDLE: begin
                if (miss_cache) begin
                    next_state = READ;
                end
            end

            READ: begin
                busy_rd  = 1'b1;
                ren_mem  = 1'b1;
                // Use the latched miss line base while refilling all banks.
                raddr_mem = make_bank_addr(miss_addr_q, count);

                if (rvalid_mem) begin
                    wen_rd = 1'b1;
                    if (count == 2'b11) begin
                        finish_rd = 1'b1;
                        next_state = miss_need_wb_q ? WRITE : IDLE;
                    end
                end
            end

            WRITE: begin
                wen_mem = 1'b1;
                if (wvalid_mem) begin
                    if (count == 2'b11) begin
                        finish_wb = 1'b1;
                        next_state = IDLE;
                    end
                end
            end

            default: begin
                next_state = IDLE;
            end
        endcase
    end

    always_ff @(posedge clk or posedge rst) begin
        if (rst || switch_mode) begin
            current_state  <= IDLE;
            count          <= 2'b0;
            miss_addr_q    <= '0;
            miss_set_q     <= 1'b0;
            miss_need_wb_q <= 1'b0;
        end else begin
            current_state <= next_state;

            if (current_state == IDLE && miss_cache) begin
                miss_addr_q    <= addr_cache;
                miss_set_q     <= set_cache;
                miss_need_wb_q <= need_wb;
            end

            if (current_state == READ && rvalid_mem) begin
                count <= count + 1'b1;
            end else if (current_state == WRITE && wvalid_mem) begin
                count <= count + 1'b1;
            end else if (current_state == IDLE) begin
                count <= 2'b0;
            end
        end
    end

    assign addr_rd   = raddr_mem;
    assign data_rd   = rdata_mem;
    assign waddr_mem = make_bank_addr(addr_mem, count); // 来自 WriteBuffer 的地址
    assign wdata_mem = data_mem; // 来自 WriteBuffer 的数据
    assign wmask_mem = {BYTE_NUM{1'b1}}; // 写回内存通常是全掩码


    
endmodule

