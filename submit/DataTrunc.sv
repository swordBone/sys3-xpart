`include "core_struct.vh"

module DataTrunc (
    input CorePack::data_t dmem_rdata,
    input CorePack::mem_op_enum mem_op,
    input CorePack::addr_t dmem_raddr,
    output CorePack::data_t read_data
);

import CorePack::*;
// 计算地址低3位，确定字节位置(0-7)
logic [2:0] byte_offset;
assign byte_offset = dmem_raddr[2:0];
// 根据偏移量选择对应的数据段
logic [63:0] aligned_data;
assign aligned_data = dmem_rdata >> (byte_offset * 8);
always_comb begin
    case(mem_op)
        MEM_B:   read_data = {{56{aligned_data[7]}}, aligned_data[7:0]};
        MEM_H:   read_data = {{48{aligned_data[15]}}, aligned_data[15:0]};
        MEM_W:   read_data = {{32{aligned_data[31]}}, aligned_data[31:0]};
        MEM_D:   read_data = aligned_data;
        MEM_UB:  read_data = {56'b0, aligned_data[7:0]};
        MEM_UH:  read_data = {48'b0, aligned_data[15:0]};
        MEM_UW:  read_data = {32'b0, aligned_data[31:0]};
        default: read_data = '0;
    endcase
end

endmodule