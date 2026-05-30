`include "core_struct.vh"

module MaskGen(
    input CorePack::mem_op_enum mem_op,
    input CorePack::addr_t dmem_waddr,
    output CorePack::mask_t dmem_wmask
);

  import CorePack::*;

  logic [2:0] byte_offset;
  assign byte_offset = dmem_waddr[2:0];

  always_comb begin
    case(mem_op)
      MEM_B, MEM_UB: dmem_wmask = 8'b00000001 << byte_offset;
      MEM_H, MEM_UH:dmem_wmask = 8'b00000011 << byte_offset;
      MEM_W, MEM_UW: dmem_wmask = 8'b00001111 << byte_offset;
      MEM_D: dmem_wmask = 8'b11111111;
      default:dmem_wmask = 8'b00000000;
    endcase
  end
endmodule