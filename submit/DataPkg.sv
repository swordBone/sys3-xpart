`include "core_struct.vh"

module DataPkg(
    input CorePack::mem_op_enum mem_op,
    input CorePack::data_t reg_data,
    input CorePack::addr_t dmem_waddr,
    output CorePack::data_t dmem_wdata
);

  import CorePack::*;

  // 计算地址低3位，确定字节位置(0-7)
  logic [2:0] byte_offset;
  assign byte_offset = dmem_waddr[2:0];

  // 根据存储类型和偏移量准备数据
  always_comb begin
    case(mem_op)
      MEM_B, MEM_UB: dmem_wdata = reg_data << (byte_offset * 8);
      MEM_H, MEM_UH:dmem_wdata = {48'b0 ,reg_data[15:0]} << (byte_offset * 8);
      MEM_W, MEM_UW:dmem_wdata = {32'b0 ,reg_data[31:0]} << (byte_offset * 8);
      MEM_D:dmem_wdata = reg_data;
    default dmem_wdata = '0;
    endcase
  end

endmodule