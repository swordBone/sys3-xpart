`include"mem_ift.vh"
module Mem2Axi (
    input logic clk,
    input logic rstn,
    Mem_ift.Slave mem_ift,
    Axi_ift.Master axi_ift
);
    initial begin
        assert(axi_ift.DATA_WIDTH == mem_ift.DATA_WIDTH) 
        else begin
            $display("the data width of axi_ift and mem_ift are different");
            $finish;
        end

        assert(axi_ift.ADDR_WIDTH == mem_ift.ADDR_WIDTH) 
        else begin
            $display("the addr width of axi_ift and mem_ift are different");
            $finish;
        end
    end
    assign axi_ift.r_request_bits.raddr = mem_ift.r_request_bits.raddr;
    assign axi_ift.r_request_valid = mem_ift.r_request_valid;
    assign mem_ift.r_request_ready =axi_ift.r_request_ready;

    assign mem_ift.r_reply_bits.rdata = axi_ift.r_reply_bits.rdata;
    assign mem_ift.r_reply_bits.rresp = axi_ift.r_reply_bits.rresp;
    assign mem_ift.r_reply_valid = axi_ift.r_reply_valid;
    assign axi_ift.r_reply_ready = mem_ift.r_reply_ready;

    logic [mem_ift.ADDR_WIDTH-1:0] waddr_data;
    logic [mem_ift.DATA_WIDTH-1:0] wdata_data;
    logic [mem_ift.DATA_WIDTH/8-1:0] wmask_data;
    logic w_busy;
    logic waddr_pending;
    logic wdata_pending;

    assign mem_ift.w_request_ready = ~w_busy;
    assign axi_ift.w_addr_request_bits.waddr = waddr_data;
    assign axi_ift.w_addr_request_valid = w_busy & waddr_pending;
    assign axi_ift.w_data_request_bits.wdata = wdata_data;
    assign axi_ift.w_data_request_bits.wstrb = wmask_data;
    assign axi_ift.w_data_request_valid = w_busy & ~waddr_pending & wdata_pending;

    assign mem_ift.w_reply_bits.bresp = axi_ift.w_reply_bits.bresp;
    assign mem_ift.w_reply_valid = axi_ift.w_reply_valid;
    assign axi_ift.w_reply_ready = mem_ift.w_reply_ready;

    always_ff@(posedge clk)begin
        if(~rstn)begin
            waddr_data <= {mem_ift.ADDR_WIDTH{1'b0}};
            wdata_data <= {mem_ift.DATA_WIDTH{1'b0}};
            wmask_data <= {mem_ift.DATA_WIDTH/8{1'b0}};
            w_busy <= 1'b0;
            waddr_pending <= 1'b0;
            wdata_pending <= 1'b0;
        end else begin
            if (~w_busy && mem_ift.w_request_valid) begin
                waddr_data <= mem_ift.w_request_bits.waddr;
                wdata_data <= mem_ift.w_request_bits.wdata;
                wmask_data <= mem_ift.w_request_bits.wmask;
                w_busy <= 1'b1;
                waddr_pending <= 1'b1;
                wdata_pending <= 1'b1;
            end
            if (w_busy && waddr_pending && axi_ift.w_addr_request_ready)
                waddr_pending <= 1'b0;
            if (w_busy && ~waddr_pending && wdata_pending && axi_ift.w_data_request_ready)
                wdata_pending <= 1'b0;
            if (w_busy && axi_ift.w_reply_valid && mem_ift.w_reply_ready) begin
                w_busy <= 1'b0;
                waddr_pending <= 1'b0;
                wdata_pending <= 1'b0;
            end
        end
    end

endmodule
