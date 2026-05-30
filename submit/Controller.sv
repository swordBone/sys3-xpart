`include "core_struct.vh"
`include "csr_struct.vh"

module controller (
    input CorePack::inst_t inst,
    input [1:0] priv,
    output logic we_reg,
    output logic we_mem,
    output logic re_mem,
    output logic npc_sel,
    output CorePack::imm_op_enum immgen_op,
    output CorePack::alu_op_enum alu_op,
    output CorePack::cmp_op_enum cmp_op,
    output CorePack::alu_asel_op_enum alu_asel,
    output CorePack::alu_bsel_op_enum alu_bsel,
    output CorePack::wb_sel_op_enum wb_sel,
    output CorePack::mem_op_enum mem_op,
    // CSR 控制信号
    output logic we_csr,
    output logic [1:0] csr_ret,
    output CsrPack::csr_alu_op_enmu csr_alu_op,
    output CsrPack::csr_alu_asel_op_enum csr_alu_asel,
    output CsrPack::csr_alu_bsel_op_enum csr_alu_bsel,
    output logic is_csr_illegal
);
    import CorePack::*;
    import CsrPack::*; 
    
    // 指令字段解码
    opcode_t opcode = inst[6:0];
    funct3_t funct3 = inst[14:12];
    funct7_t funct7 = inst[31:25];

    // CSR 属性解码 (提取地址和属性)
    wire [11:0] csr_addr_bits = inst[31:20];
    wire [1:0]  csr_req_priv  = csr_addr_bits[9:8];
    wire        csr_readonly  = (csr_addr_bits[11:10] == 2'b11);

    // 判断是否为 System 指令
    wire inst_system  = (opcode == 7'b1110011); 
    
    // 判断当前指令是否尝试“写入” CSR
    wire is_csr_write_attempt = (funct3 == 3'b001) || (funct3 == 3'b101) || 
                                ((funct3[1:0] != 2'b00) && (inst[19:15] != 5'b00000));

    // 【核心逻辑】判断 CSR 操作是否非法
    assign is_csr_illegal = inst_system && (funct3 != 3'b000) && (
                                (priv < csr_req_priv) || 
                                (csr_readonly && is_csr_write_attempt)
                            );

    // 指令类型判断
    wire inst_load    = (opcode == LOAD_OPCODE);
    wire inst_store   = (opcode == STORE_OPCODE);
    wire inst_imm     = (opcode == IMM_OPCODE);
    wire inst_immw    = (opcode == IMMW_OPCODE);
    wire inst_reg     = (opcode == REG_OPCODE);
    wire inst_regw    = (opcode == REGW_OPCODE);
    wire inst_branch  = (opcode == BRANCH_OPCODE);
    wire inst_jal     = (opcode == JAL_OPCODE);
    wire inst_jalr    = (opcode == JALR_OPCODE);
    wire inst_lui     = (opcode == LUI_OPCODE);
    wire inst_auipc   = (opcode == AUIPC_OPCODE);

    // 基础控制信号 (保持 assign)
    assign we_reg  = inst_load || inst_imm || inst_immw || inst_reg || inst_regw || 
                     inst_jal || inst_jalr || inst_lui || inst_auipc || 
                     (inst_system && (funct3 != 3'b000) && !is_csr_illegal);
                     
    assign we_mem  = inst_store;
    assign re_mem  = inst_load;
    assign npc_sel = inst_branch || inst_jal || inst_jalr;

    // 写回数据选择 (保持 assign)
    assign wb_sel = (inst_store || inst_branch) ? WB_SEL0 :
                    (inst_load) ? WB_SEL_MEM :
                    (inst_jal || inst_jalr) ? WB_SEL_PC : 
                    WB_SEL_ALU;

    always_comb begin
        // --- 1. 默认值初始化 ---
        alu_op    = ALU_DEFAULT;
        cmp_op    = CMP_NO;
        mem_op    = MEM_NO;
        immgen_op = IMM0;
        
        we_csr       = 1'b0;
        csr_ret      = 2'b00;
        csr_alu_op   = CSR_ALU_OR; 
        csr_alu_asel = ASEL_CSRREG;
        csr_alu_bsel = BSEL_GPREG;

        // --- 2. ALU Mux 默认逻辑 (从 assign 移入) ---
        // ALU A Select
        if (inst_jal || inst_auipc || inst_branch) 
            alu_asel = ASEL_PC;
        else if (inst_lui) 
            alu_asel = ASEL0;
        else 
            alu_asel = ASEL_REG;

        // ALU B Select
        if (inst_imm || inst_immw || inst_load || inst_store || inst_jalr || inst_auipc || inst_branch || inst_jal || inst_lui)
            alu_bsel = BSEL_IMM;
        else
            alu_bsel = BSEL_REG;

        // --- 3. 具体指令解码 ---
        if (inst_imm ) begin
            immgen_op = I_IMM;
            case(funct3)
                3'b000: alu_op = ALU_ADD;
                3'b010: alu_op = ALU_SLT;
                3'b011: alu_op = ALU_SLTU;
                3'b100: alu_op = ALU_XOR;
                3'b110: alu_op = ALU_OR;
                3'b111: alu_op = ALU_AND;
                3'b001: begin 
                    if(inst[31:26] == 6'b000000) alu_op = ALU_SLL;
                    else alu_op = ALU_DEFAULT;
                end
                3'b101: begin 
                    if(inst[31:26] == 6'b000000) alu_op = ALU_SRL;
                    else if (inst[31:26] == 6'b010000) alu_op = ALU_SRA;
                    else alu_op = ALU_DEFAULT;
                end
                default: alu_op = ALU_DEFAULT;
            endcase
        end
        else if (inst_immw) begin
            immgen_op = I_IMM;
            case(funct3)
                3'b000: alu_op = ALU_ADDW;
                3'b001: begin 
                    if(funct7 == 7'b0000000) alu_op = ALU_SLLW;
                    else alu_op = ALU_DEFAULT;
                end
                3'b101: begin 
                    if(funct7 == 7'b0000000) alu_op = ALU_SRLW;
                    else if (funct7 == 7'b0100000) alu_op = ALU_SRAW;
                    else alu_op = ALU_DEFAULT;
                end
                default: alu_op = ALU_DEFAULT;
            endcase
        end
        else if (inst_reg || inst_regw) begin
            if (funct7[5]) begin 
                case(funct3)
                    3'b000: alu_op = inst_regw ? ALU_SUBW : ALU_SUB; 
                    3'b101: alu_op = inst_regw ? ALU_SRAW : ALU_SRA; 
                    default: alu_op = ALU_DEFAULT;
                endcase
            end 
            else begin
                case(funct3)
                    3'b000: alu_op = inst_regw ? ALU_ADDW : ALU_ADD; 
                    3'b001: alu_op = inst_regw ? ALU_SLLW : ALU_SLL; 
                    3'b010: alu_op = ALU_SLT;                        
                    3'b011: alu_op = ALU_SLTU;                       
                    3'b100: alu_op = ALU_XOR;                        
                    3'b101: alu_op = inst_regw ? ALU_SRLW : ALU_SRL; 
                    3'b110: alu_op = ALU_OR;                         
                    3'b111: alu_op = ALU_AND;                        
                    default: alu_op = ALU_DEFAULT;
                endcase
            end
        end
        else if (inst_load) begin
            immgen_op = I_IMM;
            alu_op    = ALU_ADD;
            case(funct3)
                3'b000: mem_op = MEM_B;    
                3'b001: mem_op = MEM_H;    
                3'b010: mem_op = MEM_W;    
                3'b011: mem_op = MEM_D;    
                3'b100: mem_op = MEM_UB;   
                3'b101: mem_op = MEM_UH;   
                3'b110: mem_op = MEM_UW;   
                default: mem_op = MEM_NO;
            endcase
        end
        else if (inst_store) begin
            immgen_op = S_IMM;
            alu_op    = ALU_ADD;
            case(funct3)
                3'b000: mem_op = MEM_B;    
                3'b001: mem_op = MEM_H;    
                3'b010: mem_op = MEM_W;    
                3'b011: mem_op = MEM_D;    
                default: mem_op = MEM_NO;
            endcase
        end
        else if (inst_branch) begin
            immgen_op = B_IMM;
            alu_op    = ALU_ADD;
            case(funct3)
                3'b000: cmp_op = CMP_EQ;   
                3'b001: cmp_op = CMP_NE;   
                3'b100: cmp_op = CMP_LT;   
                3'b101: cmp_op = CMP_GE;   
                3'b110: cmp_op = CMP_LTU;  
                3'b111: cmp_op = CMP_GEU;  
                default: cmp_op = CMP_NO;
            endcase
        end
        else if (inst_jal) begin
            immgen_op = UJ_IMM;
            alu_op    = ALU_ADD;
        end
        else if (inst_lui) begin
            immgen_op = U_IMM;
            alu_op    = ALU_ADD;
        end
        else if (inst_auipc) begin
            immgen_op = U_IMM;
            alu_op    = ALU_ADD;
        end
        else if (inst_jalr) begin
            immgen_op = I_IMM;
            alu_op    = ALU_ADD;
        end
        // ---------------------------------------------------------------------
        // System 指令 (CSR 读写 与 特权指令)
        // ---------------------------------------------------------------------
        else if (inst_system) begin
            // 1. CSR 读写指令 (funct3 != 0)
            if (funct3 != 3'b000) begin
                if (!is_csr_illegal) begin
                    we_csr = 1'b1;
                end
                else begin
                    we_csr = 1'b0;
                end 
                immgen_op = CSR_IMM; 
                alu_op   = ALU_ADD; 
                alu_asel = ASEL0;
                alu_bsel = BSEL_REG;

                // CSR ALU 逻辑
                case (funct3[1:0])
                    2'b01: csr_alu_op = CSR_ALU_ADD;    // RW
                    2'b10: csr_alu_op = CSR_ALU_OR;     // RS
                    2'b11: csr_alu_op = CSR_ALU_ANDNOT; // RC
                    default: csr_alu_op = CSR_ALU_OR;
                endcase

                if (inst[14]) begin
                    csr_alu_bsel = BSEL_CSRIMM; 
                end else begin
                    csr_alu_bsel = BSEL_GPREG; 
                end

                if (funct3[1:0] == 2'b01) begin
                    csr_alu_asel = ASEL_CSR0;
                end else begin
                    csr_alu_asel = ASEL_CSRREG;
                end
            end 
            // 2. 特权指令 (ECALL, MRET, SRET)
            else begin
                if (inst[31:20] == 12'h302) begin      // MRET
                    csr_ret = 2'b10;
                end else if (inst[31:20] == 12'h102) begin // SRET
                    csr_ret = 2'b01;
                end
            end
        end
    end
endmodule