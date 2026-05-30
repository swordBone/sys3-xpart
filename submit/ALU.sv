module ALU (
  input  CorePack::data_t a,
  input  CorePack::data_t b,
  input  CorePack::alu_op_enum  alu_op,
  output CorePack::data_t res
);

  import CorePack::*;
  
  logic signed [xLen-1:0] signed_a;
  logic signed [xLen-1:0] signed_b;
  logic signed [31:0] signed_a32;
  logic signed [31:0] signed_b32;
  
  assign signed_a = a;
  assign signed_b = b;
  assign signed_a32 = a[31:0];  // 取低32位进行符号扩展
  assign signed_b32 = b[31:0];  // 取低32位进行符号扩展
  logic [31:0] tmp ;  // 用于32位加法的临时变量
  always_comb begin
    tmp = 32'b0;  // 默认值
    case(alu_op)
      ALU_ADD:  res = a + b;
      ALU_SUB:  res = a - b;
      ALU_AND:  res = a & b;
      ALU_OR:   res = a | b;
      ALU_XOR:  res = a ^ b;
      ALU_SLT:  res = {63'b0, signed_a < signed_b};
      ALU_SLTU: res = {63'b0, a < b};
      ALU_SLL:  res = a << b[5:0];  // 只使用低6位作为移位量
      ALU_SRL:  res = a >> b[5:0];
      ALU_SRA:  res = signed_a >>> b[5:0];
      ALU_ADDW:begin
        tmp = a[31:0] + b[31:0];  // 32位加法
        res = {{32{tmp[31]}}, tmp};  // 32位加法，符号扩展
      end 
      ALU_SUBW:begin
        tmp = a[31:0] - b[31:0];  // 32位减法
        res = {{32{tmp[31]}}, tmp};  // 32位减法，符号扩展
      end 
      ALU_SLLW:begin
        tmp = a[31:0] << b[4:0];  // 32位移位，只使用低5位
        res = {{32{tmp[31]}}, tmp};  // 符号扩展
      end
      ALU_SRLW:begin
        tmp = a[31:0] >> b[4:0];  // 32位逻辑右移，只使用低5位
        res = {{32{tmp[31]}}, tmp};  // 符号扩展
      end
      ALU_SRAW:begin
        tmp = signed_a32 >>> b[4:0];  // 32位算术右移，只使用低5位
        res = {{32{tmp[31]}}, tmp};  // 符号扩展
      end
      default:  res = '0;  // ALU_DEFAULT情况
    endcase
  end

endmodule