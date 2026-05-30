`include"core_struct.vh"
module Cmp (
    input CorePack::data_t a,
    input CorePack::data_t b,
    input CorePack::cmp_op_enum cmp_op,
    output cmp_res
);

    import CorePack::*;

    logic result;
    always_comb begin
        result = 1'b0;
        case(cmp_op) 
            CMP_NO:
                result = 1'b0;
            CMP_EQ:
                if(a == b) begin
                    result = 1'b1;
                end
            CMP_NE:
                if(a != b) begin
                    result = 1'b1;
                end
            CMP_LT:
                if($signed(a) < $signed(b)) begin   
                    result = 1'b1;
                end
            CMP_GE:
                if($signed(a) >= $signed(b)) begin
                    result = 1'b1;
                end
            CMP_LTU:
                if(a < b) begin
                    result = 1'b1;
                end
            CMP_GEU:
                if (a >= b) begin
                    result = 1'b1;
                end
            default:
                result = 1'b0;
        endcase
    end
    assign cmp_res = result;
endmodule