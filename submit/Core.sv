`include "core_struct.vh"
`include "mem_ift.vh"
`include "csr_struct.vh"

import PipelinePack::*;
import CsrPack::*;

module Core (
    input  logic              clk,
    input  logic              rst,
    input  logic              time_int,
    input  CsrPack::ExceptPack except_mmu,

    Mem_ift.Master imem_ift,
    Mem_ift.Master dmem_ift,

    output CorePack::data_t   satp,
    output logic [1:0]        output_priv,
    output CorePack::data_t   pc_if,
    output CorePack::data_t   pc_mem,
    output logic              cosim_valid,
    output CorePack::CoreInfo cosim_core_info,
    output CsrPack::CSRPack   cosim_csr_info,
    output logic              cosim_interrupt,
    output logic              cosim_switch_mode,
    output CorePack::data_t   cosim_cause
);
    import CorePack::*;
    
    //==========================================================================
    // 状态机定义
    //==========================================================================
    typedef enum logic [2:0] {
        ST_IDLE, 
        ST_IF1, 
        ST_IF2, 
        ST_WAIT1, 
        ST_WAIT2, 
        ST_MEM1, 
        ST_MEM2 
    } fsm_state_t;

    function automatic logic mem_access_pending(
        input logic valid,
        input logic re_mem,
        input logic we_mem
    );
        return valid && (re_mem || we_mem);
    endfunction

    function automatic logic mem2_done(
        input logic hit,
        input logic resp_fire,
        input logic ren_mem
    );
        return hit || resp_fire || !ren_mem;
    endfunction

    function automatic logic [63:0] select_next_pc(
        input logic        trap_sw,
        input logic        bp_mismatch,
        input logic        pred_jump,
        input logic        icache_hit,
        input logic [63:0] trap_pc,
        input logic [63:0] bp_pc,
        input logic [63:0] pred_target,
        input logic [63:0] seq_pc
    );
        if (trap_sw) begin
            return trap_pc;
        end else if (bp_mismatch) begin
            return bp_pc;
        end else if (pred_jump && icache_hit) begin
            return pred_target;
        end else begin
            return seq_pc;
        end
    endfunction

    fsm_state_t current_state, next_state;
    
    // 流水线控制
    logic       pipe_stall;
    logic       pipe_flush;
    logic       load_hazard_flush;
    logic       if_id_stall;
    logic       id_ex_stall;
    logic       csr_ret_inflight;
    logic       csr_ret_in_exmem;
    
    // 总线握手信号
    logic       imem_req_fire;
    logic       imem_resp_fire;
    logic       dmem_req_fire;
    logic       dmem_resp_fire;
    
    //==========================================================================
    // 四级流水线寄存器
    //==========================================================================
    IFID        r_ifid;
    IFID        next_ifid;
    IDEXE       r_idex;
    IDEXE       next_idex;
    EXEMEM      r_exmem;
    EXEMEM      next_exmem;
    MEMWB       r_memwb;
    MEMWB       next_memwb;
    MEMWB       cosim_memwb;

    //==========================================================================
    // 取指阶段信号
    //==========================================================================
    logic [63:0] pc_current;
    logic [63:0] pc_next;
    logic [63:0] pc_to_mem;
    logic [31:0] inst_fetched;
    
    //==========================================================================
    // 分支预测相关信号
    //==========================================================================
    logic        bp_jump_pred_if;
    logic [63:0] bp_pc_target_if;
    logic        bp_mismatch_exe;
    logic [63:0] bp_correct_pc_exe;
    
    logic        bp_jump_pred_if_reg;
    logic [63:0] bp_pc_target_if_reg;
    
    // 性能计数器
    logic [31:0] total_branches;
    logic [31:0] mispredicted_branches;
    
    //==========================================================================
    // 译码阶段信号
    //==========================================================================
    logic [4:0]  inst_rs1_field;
    logic [4:0]  inst_rs2_field;
    logic [4:0]  inst_rd_field;
    logic [11:0] inst_csr_field;
    logic [63:0] decoded_imm;
    
    assign inst_rs1_field = r_ifid.inst[19:15];
    assign inst_rs2_field = r_ifid.inst[24:20];
    assign inst_rd_field  = r_ifid.inst[11:7];
    assign inst_csr_field = r_ifid.inst[31:20];
    
    // 控制信号打包
    struct packed {
        logic           reg_we;
        logic           mem_we;
        logic           mem_re;
        logic           npc_branch;
        alu_op_enum     alu_op;
        cmp_op_enum     cmp_op;
        alu_asel_op_enum alu_asel;
        alu_bsel_op_enum alu_bsel;
        wb_sel_op_enum   wb_sel;
        mem_op_enum      mem_op;
        imm_op_enum      imm_op;
        logic           csr_we;
        logic [1:0]     csr_ret;
        CsrPack::csr_alu_op_enmu      csr_op;
        CsrPack::csr_alu_asel_op_enum csr_asel;
        CsrPack::csr_alu_bsel_op_enum csr_bsel;
    } ctrl_bus;
    
    wire ctrl_csr_illegal;
    
    // 寄存器堆数据与前递
    logic [63:0] rdata1, rdata2;
    logic [63:0] fwd_data_id1, fwd_data_id2;
    
    // 异常处理
    ExceptPack   except_raw, except_aligned_id;
    logic        except_occur_id;

    //==========================================================================
    // 执行阶段信号
    //==========================================================================
    logic [63:0] alu_operand_a, alu_operand_b;
    logic [63:0] alu_result;
    logic        cmp_result;
    
    wire branch_valid = r_idex.valid && r_idex.npc_sel;
    wire is_branch = (r_idex.inst[6:0] == 7'b1100011) && cmp_result;
    wire is_jal   = (r_idex.inst[6:0] == 7'b1101111);
    wire is_jalr  = (r_idex.inst[6:0] == 7'b1100111);
    wire is_jump_inst = is_branch || is_jal || is_jalr;
    
    // 前递条件
    logic        fwd_cond_ex_rs1_wb;
    logic        fwd_cond_ex_rs1_mm;
    logic        fwd_cond_ex_rs2_wb;
    logic        fwd_cond_ex_rs2_mm;
    
    logic [63:0] fwd_data_ex1;
    logic [63:0] fwd_data_ex2;
    logic [63:0] fwd_csr_val;
    
    // CSR ALU
    logic [63:0] csr_opa, csr_opb, csr_alu_out;
    logic [63:0] csr_immediate;
    
    // 执行阶段异常
    logic        addr_misaligned;
    ExceptPack   except_combined;
    
    //==========================================================================
    // 访存阶段信号
    //==========================================================================
    ExceptPack   except_mem_stage;
    logic [63:0] mem_write_data;
    logic [7:0]  mem_write_mask_exmem;
    logic [63:0] load_data_aligned_out;
    logic [63:0] load_data_held;

    //==========================================================================
    // 写回阶段信号
    //==========================================================================
    ExceptPack   except_wb_stage, except_commit;
    
    // CSR 接口
    logic [1:0]  csr_priv_level;
    logic        trap_switch;
    logic [63:0] trap_pc_value;
    data_t       csr_read_val;

    //==========================================================================
    // 实例化分支预测器
    //==========================================================================
    BranchPrediction #(
        .DEPTH(32)
    ) u_bp_inst (
        .clk              (clk),
        .rst              (rst),
        .pc_if            (pc_current),
        .jump_pred_if     (bp_jump_pred_if),
        .pc_target_if     (bp_pc_target_if),
        .pc_exe           (r_idex.pc),
        .pc_target_exe    (alu_result),
        .is_jump_exe      (is_jump_inst),
        .inst_is_jump_exe (branch_valid),
        .pred_mismatch_exe(bp_mismatch_exe),
        .correct_pc_exe   (bp_correct_pc_exe)
    );

    //==========================================================================
    // 寄存分支预测信号（仅用于非关键路径）
    //==========================================================================
    always_ff @(posedge clk) begin
        bp_jump_pred_if_reg <= bp_jump_pred_if;
        bp_pc_target_if_reg <= bp_pc_target_if;
    end

    //==========================================================================
    // 总线接口控制
    //==========================================================================
    assign imem_req_fire  = imem_ift.r_request_valid && imem_ift.r_request_ready;
    assign imem_resp_fire = imem_ift.r_reply_ready && imem_ift.r_reply_valid;
    assign dmem_req_fire  = (dmem_ift.r_request_valid && dmem_ift.r_request_ready) || 
                            (dmem_ift.w_request_valid && dmem_ift.w_request_ready);
    assign dmem_resp_fire = (dmem_ift.r_reply_ready && dmem_ift.r_reply_valid) || 
                            (dmem_ift.w_reply_ready && dmem_ift.w_reply_valid);

    //==========================================================================
    // 总线状态机
    //==========================================================================
    always_comb begin
        next_state = current_state;
        case (current_state)
            ST_IDLE:   next_state = ST_IF1;
            
            ST_IF1: begin
                if ((r_idex.re_mem && r_idex.valid) || (r_idex.we_mem && r_idex.valid))
                    next_state = ST_WAIT1;
                else if (imem_req_fire)
                    next_state = ST_IF2;
            end
            
            ST_IF2:    next_state = hit_icache ? ST_IDLE : ST_IF2;
            ST_WAIT1: begin
                // If there is no outstanding IMEM transaction, proceed to data-memory stage directly.
                // Otherwise wait for IMEM response in ST_WAIT2.
                next_state = imem_outstanding ? ST_WAIT2 : ST_MEM1;
            end
            
            ST_WAIT2: begin
                if (imem_resp_fire) begin
                    if (mem_access_pending(r_exmem.valid, r_exmem.re_mem, r_exmem.we_mem))
                        next_state = ST_MEM1;
                    else
                        next_state = ST_IDLE;
                end else if (!imem_outstanding) begin
                    // Defensive exit: if outstanding was already cleared before entering ST_WAIT2,
                    // do not deadlock waiting for a response pulse that has already passed.
                    if (mem_access_pending(r_exmem.valid, r_exmem.re_mem, r_exmem.we_mem))
                        next_state = ST_MEM1;
                    else
                        next_state = ST_IDLE;
                end
            end
            
            ST_MEM1: begin
                // Cache hit memory ops do not need external bus request; do not stall in MEM1.
                if (!r_exmem.valid || !(r_exmem.re_mem || r_exmem.we_mem) || hit_cpu)
                    next_state = ST_IDLE;
                else
                    next_state = dmem_req_fire ? ST_MEM2 : ST_MEM1;
            end
            ST_MEM2: begin
                // Cache miss refill is multi-beat; only leave when cache reports hit.
                // MMIO remains single-beat and exits on bus response.
                if (is_mmio_addr)
                    next_state = dmem_resp_fire ? ST_IDLE : ST_MEM2;
                else
                    // Defensive fallback: allow progress when a memory response is seen,
                    // even if cache hit flag is temporarily not asserted.
                    // Also leave MEM2 if Dcache no longer requests read beats.
                    next_state = mem2_done(hit_cpu, dmem_resp_fire, dcache_ren_mem) ? ST_IDLE : ST_MEM2;
            end
            default:   next_state = ST_IDLE;
        endcase
    end
    always_ff @(posedge clk or posedge rst) begin
        if (rst) current_state <= ST_IDLE;
        else     current_state <= next_state;
    end
    // 流水线互锁逻辑
    always_comb begin
        if_id_stall = r_idex.valid && r_ifid.valid && r_idex.re_mem && 
                    (r_idex.rd != 5'd0) && 
                    ((r_idex.rd == inst_rs1_field) || (r_idex.rd == inst_rs2_field));
        
        // 2. Pass this stall to insert a bubble into ID/EXE
        id_ex_stall = if_id_stall; 
    end

    assign pipe_stall = ((current_state == ST_WAIT1) || (current_state == ST_WAIT2) || 
                         (current_state == ST_MEM1) || (current_state == ST_MEM2)) || 
                         cache_stall;
    // IMEM接口
    logic imem_outstanding;

    always_ff @(posedge clk or posedge rst) begin
        if (rst || trap_switch) begin
            imem_outstanding <= 1'b0;
        end else begin
            // 当发出的请求被内存接受时，标记为“正在等待响应”
            if (imem_ift.r_request_valid && imem_ift.r_request_ready) begin
                imem_outstanding <= 1'b1;
            end
            // 当内存把数据传回来时，清除标记，允许发下一个请求
            // 注意：写在后面可以覆盖上面的赋值（针对 0 延迟的理想内存模型）
            if (imem_ift.r_reply_valid && imem_ift.r_reply_ready) begin
                imem_outstanding <= 1'b0;
            end
        end
    end

    // 原来的 assign imem_ift.r_request_valid = icache_ren_mem; 改为：
    // 只有当没有 outstanding 请求时，才把 Cache 的读使能发出去！
    assign imem_ift.r_request_valid = icache_ren_mem && !imem_outstanding;
    //assign imem_ift.r_request_valid = icache_ren_mem;
    // Keep IMEM reply channel drainable to avoid deadlock with shared interconnect
    // when a pending I-cache response blocks D-cache request arbitration.
    assign imem_ift.r_reply_ready   = 1'b1;
    assign imem_ift.r_request_bits.raddr = icache_request_addr;
    assign inst_fetched = icache_inst;
    // DMEM接口
    assign dmem_ift.r_reply_ready   = 1'b1;//(current_state == ST_MEM2) && (r_exmem.re_mem && r_exmem.valid);
    assign dmem_ift.w_reply_ready   = 1'b1;//(current_state == ST_MEM2) && (r_exmem.we_mem && r_exmem.valid);
    //assign dmem_ift.w_request_valid = dcache_wen_mem;
    logic dmem_r_outstanding;
    always_ff @(posedge clk or posedge rst) begin
        if (rst || trap_switch) begin
            dmem_r_outstanding <= 1'b0;
        end else begin
            if (dmem_ift.r_request_valid && dmem_ift.r_request_ready)
                dmem_r_outstanding <= 1'b1;
            if (dmem_ift.r_reply_valid && dmem_ift.r_reply_ready)
                dmem_r_outstanding <= 1'b0;
        end
    end

    assign dmem_ift.r_request_valid = dcache_ren_mem && !dmem_r_outstanding;
    assign dmem_ift.w_request_bits.waddr = waddr_out;
    assign dmem_ift.w_request_bits.wdata = wdata_out;
    assign dmem_ift.w_request_bits.wmask = wmask_out;
    assign dmem_ift.r_request_bits.raddr = raddr_out;

    logic dmem_w_outstanding;
    always_ff @(posedge clk or posedge rst) begin
        if (rst || trap_switch) begin
            dmem_w_outstanding <= 1'b0;
        end else begin
            if (dmem_ift.w_request_valid && dmem_ift.w_request_ready)
                dmem_w_outstanding <= 1'b1;
            if (dmem_ift.w_reply_valid && dmem_ift.w_reply_ready)
                dmem_w_outstanding <= 1'b0;
        end
    end

    // 只有当前没有正在等待的写请求时，才把 Dcache 的写请求发给总线
    assign dmem_ift.w_request_valid = dcache_wen_mem && !dmem_w_outstanding;


    assign pipe_flush = trap_switch || bp_mismatch_exe;
    assign csr_ret_inflight = (r_idex.valid && (r_idex.csr_ret != 2'b00)) ||
                              (r_exmem.valid && (r_exmem.csr_ret != 2'b00));
    assign csr_ret_in_exmem = r_exmem.valid && (r_exmem.csr_ret != 2'b00);
    // Load冲刷状态机
    always_ff @(posedge clk or posedge rst) begin
        if (rst) load_hazard_flush <= 1'b0;
        else begin
            if (pipe_flush && ((current_state == ST_IF2) || (current_state == ST_WAIT1) || (current_state == ST_WAIT2))) 
                load_hazard_flush <= 1'b1;
            else if (load_hazard_flush && imem_resp_fire) 
                load_hazard_flush <= 1'b0;
        end
    end
    
    always_comb begin
        pc_next = select_next_pc(
            trap_switch,
            bp_mismatch_exe,
            bp_jump_pred_if,
            hit_icache,
            trap_pc_value,
            bp_correct_pc_exe,
            bp_pc_target_if,
            pc_current + 64'd4
        );
    end

    // always_ff @(posedge clk or posedge rst) begin
    //     if (rst) begin
    //         pc_current <= 64'h0;
    //         pc_to_mem  <= 64'h0;
    //     end 
    //     else if (pipe_flush) begin
    //         pc_current <= pc_next;
    //         pc_to_mem  <= pc_next;
    //     end 
    //     else begin
    //         case (current_state)
    //             ST_IF1: begin
    //                 //  修改处：IF1下，只要命中且下游未阻塞，就推进PC
    //                 if (hit_icache && !if_id_stall ) begin
    //                     pc_to_mem  <= pc_current;
    //                     pc_current <= pc_next;
    //                 end
    //             end
                
    //             ST_IF2: begin
    //                 //  修改处：IF2下，收到Cache填满的命中信号时推进PC
    //                 if (hit_icache && !load_hazard_flush && !if_id_stall) begin
    //                     pc_to_mem  <= pc_current;
    //                     pc_current <= pc_next;
    //                 end
    //             end
                
    //             default: begin
    //                 // 保持原值
    //             end
    //         endcase
    //     end
    // end

    //==========================================================================
    // 关键修改3: IF/ID流水线寄存器
    //==========================================================================
// IF/ID流水线寄存器组合逻辑更新
    always_comb begin
        next_ifid = r_ifid;
        
        // 只有当流水线不阻塞时，才允许写入新指令或塞入气泡
        if (!if_id_stall) begin
            next_ifid.valid = 1'b0; // 默认塞入无效气泡，除非下方成功取指
            
            case (current_state)
                ST_IF1: begin
                    // ⚠️ 修改处：增加 IF1 命中时将指令送入流水线的逻辑
                    if (hit_icache) begin
                        next_ifid.valid = 1'b1;
                        next_ifid.pc    = pc_current;
                        next_ifid.inst  = inst_fetched;
                        next_ifid.pc_4  = pc_current + 64'd4;
                    end
                end
                
                ST_IF2: begin
                    // 原本的逻辑保留，当等待结束时送入指令
                    if (hit_icache && !load_hazard_flush) begin
                        next_ifid.valid = 1'b1;
                        next_ifid.pc    = pc_current; 
                        next_ifid.inst  = inst_fetched;
                        next_ifid.pc_4  = pc_current + 64'd4;
                    end
                end
                
                default: begin
                end
            endcase
        end
    end

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            r_ifid.valid       <= 1'b0;
            r_ifid.pc          <= '0;
            r_ifid.inst        <= '0;
            r_ifid.pc_4        <= '0;
        end 
        else if (pipe_flush || csr_ret_inflight) begin
            // 发生跳转或刷新时，清空当前指令
            r_ifid.valid       <= 1'b0;
            r_ifid.pc          <= '0;
            r_ifid.inst        <= '0;
            r_ifid.pc_4        <= '0;
        end 
        else if (pipe_en) begin
            r_ifid.pc    <= pc_current;
            r_ifid.inst  <= icache_inst;
            r_ifid.valid <= 1'b1;
            r_ifid.pc_4  <= pc_current + 4;
        end
    end

    //==========================================================================
    // 控制器实例化
    //==========================================================================
    controller u_ctrl_main (
        .inst          (r_ifid.inst),
        .priv          (csr_priv_level),
        .we_reg        (ctrl_bus.reg_we),
        .we_mem        (ctrl_bus.mem_we),
        .re_mem        (ctrl_bus.mem_re),
        .npc_sel       (ctrl_bus.npc_branch),
        .immgen_op     (ctrl_bus.imm_op),
        .alu_op        (ctrl_bus.alu_op),
        .cmp_op        (ctrl_bus.cmp_op),
        .alu_asel      (ctrl_bus.alu_asel),
        .alu_bsel      (ctrl_bus.alu_bsel),
        .wb_sel        (ctrl_bus.wb_sel),
        .mem_op        (ctrl_bus.mem_op),
        .we_csr        (ctrl_bus.csr_we),
        .csr_ret       (ctrl_bus.csr_ret),
        .csr_alu_op    (ctrl_bus.csr_op),
        .csr_alu_asel  (ctrl_bus.csr_asel),
        .csr_alu_bsel  (ctrl_bus.csr_bsel),
        .is_csr_illegal(ctrl_csr_illegal)
    );

    // 立即数生成器
    ImmGen u_imm_gen_inst (
        .inst    (r_ifid.inst),
        .imm_op  (ctrl_bus.imm_op),
        .imm_out (decoded_imm)
    );

    // 通用寄存器堆
    RegFile u_gpr_file_inst (
        .clk        (clk),
        .rst        (rst),
        .we         (r_memwb.we_reg && r_memwb.valid && (!pipe_stall || trap_switch)),
        .read_addr_1(inst_rs1_field),
        .read_addr_2(inst_rs2_field),
        .write_addr (r_memwb.rd),
        .write_data (r_memwb.data_trunc),
        .read_data_1(rdata1),
        .read_data_2(rdata2)
    );

    //==========================================================================
    // ID阶段前递逻辑
    //==========================================================================
    logic id_hit_ex_rs1, id_hit_wb_rs1, id_hit_ex_rs2, id_hit_wb_rs2;
    
    assign id_hit_ex_rs1 = r_exmem.valid && r_exmem.we_reg && (r_exmem.rd != 0) && (r_exmem.rd == inst_rs1_field);
    assign id_hit_wb_rs1 = r_memwb.valid && r_memwb.we_reg && (r_memwb.rd != 0) && (r_memwb.rd == inst_rs1_field);
    assign id_hit_ex_rs2 = r_exmem.valid && r_exmem.we_reg && (r_exmem.rd != 0) && (r_exmem.rd == inst_rs2_field);
    assign id_hit_wb_rs2 = r_memwb.valid && r_memwb.we_reg && (r_memwb.rd != 0) && (r_memwb.rd == inst_rs2_field);

    // 前递选择函数
    function automatic logic [63:0] forward_sel(
        input logic [63:0] def,
        input logic        hit_wb,
        input logic        hit_mm,
        input wb_sel_op_enum wb_sel,
        input logic [63:0] wb_data,
        input logic [63:0] mm_alu,
        input logic [63:0] mm_pc
    );
        logic [63:0] res;
        res = def;
        if (hit_wb) res = wb_data;
        if (hit_mm) begin
            if (wb_sel == WB_SEL_PC)      res = mm_pc + 4;
            else if (wb_sel != WB_SEL_MEM) res = mm_alu;
        end
        return res;
    endfunction

    assign fwd_data_id1 = forward_sel(rdata1, id_hit_wb_rs1, id_hit_ex_rs1, r_exmem.wb_sel,
                                      r_memwb.data_trunc, r_exmem.alu_res, r_exmem.pc);
    assign fwd_data_id2 = forward_sel(rdata2, id_hit_wb_rs2, id_hit_ex_rs2, r_exmem.wb_sel,
                                      r_memwb.data_trunc, r_exmem.alu_res, r_exmem.pc);

    //==========================================================================
    // ID阶段异常处理
    //==========================================================================
    always_comb begin
        except_raw = '{default: 0};
        if (ctrl_csr_illegal) begin
            except_raw.except = 1'b1;
            except_raw.ecause = 64'd2;
            except_raw.etval  = {32'b0, r_ifid.inst};
            except_raw.epc    = r_ifid.pc;
        end
    end

    IDExceptExamine u_id_except_check_inst (
        .clk             (clk),
        .rst             (rst),
        .stall           (pipe_stall),
        .flush           (pipe_flush),
        .pc_id           (r_ifid.pc),
        .priv            (csr_priv_level),
        .inst_id         (r_ifid.inst),
        .valid_id        (r_ifid.valid),
        .except_id       (except_raw),
        .except_exe      (except_aligned_id),
        .except_happen_id(except_occur_id)
    );

    //==========================================================================
    // 关键修改4: ID/EXE流水线寄存器
    //==========================================================================
    always_comb begin
        next_idex = '{valid: 0, wb_sel: WB_SEL0, mem_op: MEM_NO, 
                     alu_op: ALU_ADD, cmp_op: CMP_NO, 
                     alu_a_sel: ASEL0, alu_b_sel: BSEL0, 
                     csr_alu_op: CSR_ALU_OR, 
                     csr_alu_asel: ASEL_CSRREG, 
                     csr_alu_bsel: BSEL_GPREG,
                     default: 0};
        
        if (r_ifid.valid && pipe_en && !id_ex_stall) begin
            next_idex.inst         = r_ifid.inst;
            next_idex.pc           = r_ifid.pc;
            next_idex.valid        = 1'b1;
            next_idex.rs1          = inst_rs1_field;
            next_idex.rs2          = inst_rs2_field;
            next_idex.rd           = inst_rd_field;
            next_idex.reg_data_1   = fwd_data_id1;
            next_idex.reg_data_2   = fwd_data_id2;
            next_idex.imm          = decoded_imm;
            next_idex.alu_op       = ctrl_bus.alu_op;
            next_idex.cmp_op       = ctrl_bus.cmp_op;
            next_idex.alu_a_sel    = ctrl_bus.alu_asel;
            next_idex.alu_b_sel    = ctrl_bus.alu_bsel;
            next_idex.wb_sel       = ctrl_bus.wb_sel;
            next_idex.mem_op       = ctrl_bus.mem_op;
            next_idex.we_reg       = ctrl_bus.reg_we;
            next_idex.we_mem       = ctrl_bus.mem_we;
            next_idex.re_mem       = ctrl_bus.mem_re;
            next_idex.npc_sel      = ctrl_bus.npc_branch;
            next_idex.we_csr       = ctrl_bus.csr_we;
            next_idex.csr_ret      = ctrl_bus.csr_ret;
            next_idex.csr_alu_op   = ctrl_bus.csr_op;
            next_idex.csr_alu_asel = ctrl_bus.csr_asel;
            next_idex.csr_alu_bsel = ctrl_bus.csr_bsel;
            next_idex.csr_addr     = inst_csr_field;
            next_idex.csr_val      = csr_read_val;
        end
    end

    always_ff @(posedge clk or posedge rst) begin
        // Flush ID/EX on branch/trap redirect so wrong-path instruction in ID stage is squashed.
        if (rst || (pipe_flush && (!pipe_stall || trap_switch)) || csr_ret_in_exmem) begin
            r_idex <= '{valid: 0, wb_sel: WB_SEL0, mem_op: MEM_NO, 
                        alu_op: ALU_ADD, cmp_op: CMP_NO, 
                        alu_a_sel: ASEL0, alu_b_sel: BSEL0, 
                        csr_alu_op: CSR_ALU_OR, 
                        csr_alu_asel: ASEL_CSRREG, 
                        csr_alu_bsel: BSEL_GPREG,
                        default: 0};
        end else if (!pipe_stall) begin
            r_idex <= next_idex;
        end
    end

    //==========================================================================
    // EXE阶段前递条件
    //==========================================================================
    assign fwd_cond_ex_rs1_wb = r_memwb.we_reg && r_memwb.valid && (r_memwb.rd != 0) && (r_memwb.rd == r_idex.rs1);
    assign fwd_cond_ex_rs1_mm = r_exmem.valid && r_exmem.we_reg && (r_exmem.rd != 0) && (r_exmem.rd == r_idex.rs1);
    assign fwd_cond_ex_rs2_wb = r_memwb.we_reg && r_memwb.valid && (r_memwb.rd != 0) && (r_memwb.rd == r_idex.rs2);
    assign fwd_cond_ex_rs2_mm = r_exmem.valid && r_exmem.we_reg && (r_exmem.rd != 0) && (r_exmem.rd == r_idex.rs2);

    assign fwd_data_ex1 = forward_sel(r_idex.reg_data_1, fwd_cond_ex_rs1_wb, fwd_cond_ex_rs1_mm, r_exmem.wb_sel,
                                      r_memwb.data_trunc, r_exmem.alu_res, r_exmem.pc);
    assign fwd_data_ex2 = forward_sel(r_idex.reg_data_2, fwd_cond_ex_rs2_wb, fwd_cond_ex_rs2_mm, r_exmem.wb_sel,
                                      r_memwb.data_trunc, r_exmem.alu_res, r_exmem.pc);

    // CSR前递
    wire csr_fwd_exe_valid = r_exmem.valid && r_exmem.we_csr && (r_exmem.csr_addr == r_idex.csr_addr);
    wire csr_fwd_mem_valid = r_memwb.valid && r_memwb.we_csr && (r_memwb.csr_addr == r_idex.csr_addr);
    
    logic [63:0] csr_mux_stage1, csr_mux_stage2;
    assign csr_mux_stage1 = csr_fwd_mem_valid ? r_memwb.csr_alu_res : r_idex.csr_val;
    assign csr_mux_stage2 = csr_fwd_exe_valid ? r_exmem.csr_alu_res : csr_mux_stage1;
    assign fwd_csr_val = csr_mux_stage2;

    // CSR指令检测
    wire is_csr_op = (r_idex.inst[6:0] == 7'b1110011) && (r_idex.inst[14:12] != 3'b000);

    // ALU操作数选择
    always_comb begin
        case (r_idex.alu_a_sel)
            ASEL_PC:  alu_operand_a = r_idex.pc;
            ASEL_REG: alu_operand_a = is_csr_op ? 64'h0 : fwd_data_ex1;
            default:  alu_operand_a = 64'h0;
        endcase
        
        case (1'b1)
            is_csr_op:                 alu_operand_b = fwd_csr_val;
            (r_idex.alu_b_sel == BSEL_REG): alu_operand_b = fwd_data_ex2;
            (r_idex.alu_b_sel == BSEL_IMM): alu_operand_b = r_idex.imm;
            default:                    alu_operand_b = 64'h0;
        endcase
    end

    // ALU和比较器
    ALU u_alu_inst (.a(alu_operand_a), .b(alu_operand_b), .alu_op(r_idex.alu_op), .res(alu_result));
    Cmp u_cmp_inst (.a(fwd_data_ex1), .b(fwd_data_ex2), .cmp_op(r_idex.cmp_op), .cmp_res(cmp_result));

    // CSR ALU逻辑
    assign csr_immediate = 64'(r_idex.inst[19:15]);
    assign csr_opa = (r_idex.csr_alu_asel == ASEL_CSRREG) ? fwd_csr_val : 64'b0;
    
    always_comb begin
        case (r_idex.csr_alu_bsel)
            BSEL_GPREG:  csr_opb = fwd_data_ex1;
            BSEL_CSRIMM: csr_opb = csr_immediate;
            default:     csr_opb = 64'b0;
        endcase
    end

    wire [63:0] csr_opb_not = ~csr_opb;
    always_comb begin
        case(r_idex.csr_alu_op)
            CSR_ALU_ADD:    csr_alu_out = csr_opb;
            CSR_ALU_OR:     csr_alu_out = csr_opa | csr_opb;
            CSR_ALU_ANDNOT: csr_alu_out = csr_opa & csr_opb_not;
            default:        csr_alu_out = csr_opa;
        endcase
    end

    //==========================================================================
    // 地址对齐检查
    //==========================================================================
    function automatic logic chk_malign(input mem_op_enum op, input logic [63:0] addr);
        case (op)
            MEM_D:   return (addr[2:0] != 0);
            MEM_W, MEM_UW: return (addr[1:0] != 0);
            MEM_H, MEM_UH: return (addr[0] != 0);
            default: return 1'b0;
        endcase
    endfunction

    assign addr_misaligned = chk_malign(r_idex.mem_op, alu_result);

    // 执行阶段异常聚合
    always_comb begin
        except_combined = except_aligned_id;
        if (!except_aligned_id.except && addr_misaligned && (r_idex.re_mem || r_idex.we_mem)) begin
            except_combined.except = 1'b1;
            except_combined.epc    = r_idex.pc;
            except_combined.etval  = alu_result;
            except_combined.ecause = r_idex.re_mem ? 64'd4 : 64'd6;
        end
    end

    ExceptReg u_except_reg_em_inst (
        .clk     (clk),
        .rst     (rst),
        .stall   (pipe_stall),
        .flush   (trap_switch),
        .except_i(except_combined),
        .except_o(except_mem_stage)
    );

    // 数据内存写数据/掩码生成
    DataPkg u_data_pkg (
        .mem_op      (r_idex.mem_op), 
        .reg_data    (fwd_data_ex2), 
        .dmem_waddr  (alu_result), 
        .dmem_wdata  (mem_write_data)
    );
    
    // Generate write mask from the actual EX/MEM store op to avoid stall-induced skew.
    MaskGen u_mask_gen (
        .mem_op      (r_exmem.mem_op), 
        .dmem_waddr  (r_exmem.alu_res), 
        .dmem_wmask  (mem_write_mask_exmem)
    );

    //==========================================================================
    // EXE/MEM流水线寄存器 - 修复版
    //==========================================================================
    always_comb begin
        next_exmem = '{valid: 0, wb_sel: WB_SEL0, mem_op: MEM_NO, default: 0};
        
        if (r_idex.valid && !pipe_stall) begin
            next_exmem.valid       = 1'b1;
            next_exmem.pc          = r_idex.pc;
            next_exmem.inst        = r_idex.inst;
            next_exmem.we_reg      = r_idex.we_reg;
            next_exmem.we_mem      = r_idex.we_mem;
            next_exmem.br_taken    = branch_valid && is_jump_inst;
            next_exmem.reg_data_1  = r_idex.reg_data_1;
            next_exmem.reg_data_2  = r_idex.reg_data_2;
            next_exmem.we_csr      = r_idex.we_csr;
            next_exmem.csr_ret     = r_idex.csr_ret;
            next_exmem.csr_alu_res = csr_alu_out;
            next_exmem.csr_addr    = r_idex.csr_addr;
            next_exmem.rd          = r_idex.rd;
            next_exmem.rs1         = r_idex.rs1;
            next_exmem.rs2         = r_idex.rs2;
            next_exmem.re_mem      = r_idex.re_mem;
            next_exmem.wb_sel      = r_idex.wb_sel;
            next_exmem.mem_op      = r_idex.mem_op;
            next_exmem.mem_wdata   = mem_write_data;
            next_exmem.alu_res     = alu_result;
        end
    end

    always_ff @(posedge clk or posedge rst) begin
        if (rst || trap_switch) begin
            r_exmem <= '{valid: 0, wb_sel: WB_SEL0, mem_op: MEM_NO, default: 0};
        end else if (!pipe_stall) begin
            r_exmem <= next_exmem;
        end
    end

    //==========================================================================
    // 访存阶段数据处理
    //==========================================================================
    DataTrunc u_data_trunc (
        .dmem_rdata(rdata_cpu),
        .mem_op    (r_exmem.mem_op),
        .dmem_raddr(r_exmem.alu_res),
        .read_data (load_data_aligned_out)
    );

    logic [63:0] load_data_for_wb;
    assign load_data_for_wb =
        (r_exmem.valid && r_exmem.re_mem)
            ? load_data_aligned_out
            : load_data_held;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            load_data_held <= 64'd0;
        end else if (r_exmem.valid && r_exmem.re_mem && hit_cpu) begin
            // Load hit: data is already in cache output path.
            load_data_held <= load_data_aligned_out;
        end else if (dmem_resp_fire && r_exmem.re_mem) begin
            // Load miss/MMIO: capture returning bus data.
            load_data_held <= load_data_aligned_out;
        end
    end

    ExceptReg u_except_reg_mw_inst (
        .clk     (clk),
        .rst     (rst),
        .stall   (pipe_stall),
        .flush   (trap_switch),
        .except_i(except_mem_stage),
        .except_o(except_wb_stage)
    );

    //==========================================================================
    // MEM/WB流水线寄存器
    //==========================================================================
    always_comb begin
        next_memwb = '{valid: 0, wb_sel: WB_SEL0, default: 0};
        
        if (r_exmem.valid && !pipe_stall) begin
            next_memwb.valid       = 1'b1;
            next_memwb.pc          = r_exmem.pc;
            next_memwb.inst        = r_exmem.inst;
            next_memwb.alu_res     = r_exmem.alu_res;
            next_memwb.mem_rdata   = load_data_for_wb;
            next_memwb.we_csr      = r_exmem.we_csr;
            next_memwb.csr_ret     = r_exmem.csr_ret;
            next_memwb.csr_alu_res = r_exmem.csr_alu_res;
            next_memwb.csr_addr    = r_exmem.csr_addr;
            next_memwb.read_data_1 = r_exmem.reg_data_1;
            next_memwb.mem_we      = {63'b0, r_exmem.we_mem};
            next_memwb.mem_wdata   = r_exmem.mem_wdata;
            next_memwb.br_taken    = r_exmem.br_taken;
            next_memwb.we_reg      = r_exmem.we_reg;
            next_memwb.wb_sel      = r_exmem.wb_sel;
            next_memwb.rd          = r_exmem.rd;
            next_memwb.rs1         = r_exmem.rs1;
            next_memwb.rs2         = r_exmem.rs2;
            
            case (r_exmem.wb_sel)
                WB_SEL_ALU: next_memwb.data_trunc = r_exmem.alu_res;
                WB_SEL_MEM: next_memwb.data_trunc = load_data_for_wb;
                WB_SEL_PC:  next_memwb.data_trunc = r_exmem.pc + 4;
                default:    next_memwb.data_trunc = 64'b0;
            endcase
        end
    end

    always_ff @(posedge clk or posedge rst) begin
        if (rst || trap_switch) begin
            r_memwb <= '{valid: 0, wb_sel: WB_SEL0, default: 0};
        end else if (!pipe_stall) begin
            r_memwb <= next_memwb;
        end
    end

    //==========================================================================
    // 性能计数器 - 统计分支预测准确率
    //==========================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            total_branches <= 32'd0;
            mispredicted_branches <= 32'd0;
        end else if (branch_valid) begin
            total_branches <= total_branches + 32'd1;
            if (bp_mismatch_exe) begin
                mispredicted_branches <= mispredicted_branches + 32'd1;
            end
        end
    end

    //==========================================================================
    // 写回阶段与CSR逻辑
    //==========================================================================
    assign except_commit = except_wb_stage;
    assign except_commit.except = except_wb_stage.except && r_memwb.valid;

    logic [63:0] mtime_shadow;
    logic [63:0] mtimecmp_shadow;
    logic        timer_int_shadow;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            mtime_shadow    <= 64'b0;
            mtimecmp_shadow <= 64'hffffffffffffffff;
        end else begin
            mtime_shadow <= mtime_shadow + 64'd1;
            if (r_exmem.valid && r_exmem.we_mem && (r_exmem.alu_res == 64'h0000000010002008) && hit_cpu) begin
                mtimecmp_shadow <= r_exmem.mem_wdata;
            end
        end
    end

    assign timer_int_shadow = (mtime_shadow >= mtimecmp_shadow);

    CSRModule u_csr_module (
        .clk             (clk),
        .rst             (rst),
        .csr_we_wb       (r_memwb.we_csr && r_memwb.valid && (!pipe_stall || trap_switch)),
        .csr_addr_wb     (r_memwb.csr_addr),
        .csr_val_wb      (r_memwb.csr_alu_res),
        .csr_addr_id     (inst_csr_field),
        .csr_val_id      (csr_read_val),
        .pc_ret          (except_commit.except ? r_memwb.pc : (r_memwb.pc + 64'd4)),
        .valid_wb        (r_memwb.valid),
        .time_int        (timer_int_shadow),
        .csr_ret         (r_memwb.csr_ret),
        .except_commit   (except_commit),
        .except_mmu      (except_mmu),
        .priv            (csr_priv_level),
        .switch_mode     (trap_switch),
        .pc_csr          (trap_pc_value),
        .satp            (satp),
        .cosim_interrupt (cosim_interrupt),
        .cosim_cause     (cosim_cause),
        .cosim_csr_info  (cosim_csr_info)
    );

    //==========================================================================
    // CoSim输出映射
    //==========================================================================
    assign cosim_memwb                = r_memwb;
    assign output_priv                = csr_priv_level;
    assign pc_if                      = pc_current;
    assign pc_mem                     = r_exmem.pc;
    assign cosim_switch_mode          = trap_switch;
    assign cosim_valid                = r_memwb.valid && (!pipe_stall || trap_switch);
    assign cosim_core_info.mem_addr   = cosim_memwb.alu_res;
    assign cosim_core_info.mem_we     = cosim_memwb.mem_we;
    assign cosim_core_info.mem_wdata  = cosim_memwb.mem_wdata;
    assign cosim_core_info.mem_rdata  =
        (cosim_memwb.wb_sel == WB_SEL_MEM) ? cosim_memwb.data_trunc : cosim_memwb.mem_rdata;
    assign cosim_core_info.pc         = cosim_memwb.pc;
    assign cosim_core_info.inst       = {32'b0, cosim_memwb.inst};
    assign cosim_core_info.rs1_id     = {59'b0, cosim_memwb.rs1};
    assign cosim_core_info.rs1_data   = cosim_memwb.read_data_1;
    assign cosim_core_info.rs2_id     = {59'b0, cosim_memwb.rs2};
    assign cosim_core_info.rs2_data   = cosim_memwb.read_data_2;
    assign cosim_core_info.alu        = cosim_memwb.alu_res;
    assign cosim_core_info.br_taken   = {63'b0, cosim_memwb.br_taken};
    assign cosim_core_info.npc        = cosim_memwb.pc + 64'd4;
    assign cosim_core_info.rd_we      = {63'b0, cosim_memwb.we_reg};
    assign cosim_core_info.rd_id      = {59'b0, cosim_memwb.rd};
    assign cosim_core_info.rd_data    = cosim_memwb.data_trunc;

    //lab2 add
    CorePack::inst_t icache_inst;
    CorePack::addr_t icache_request_addr;
    logic icache_ren_mem;
    logic hit_icache;

    Icache icache(
        .clk(clk),
        .rst(rst),
        .pc(pc_current),
        .imem_data(imem_ift.r_reply_bits.rdata),
        .switch_mode(trap_switch),
        .rvalid_in(imem_ift.r_reply_valid),
        
        .inst(icache_inst),
        .icache_request_addr(icache_request_addr),
        .ren_imem(icache_ren_mem),
        .hit_icache(hit_icache)
    );

    logic hit_cpu, dcache_ren_mem, dcache_wen_mem, is_mmio_addr;
    CorePack::data_t  rdata_cpu;
    CorePack::addr_t  raddr_out;
    CorePack::addr_t  waddr_out;
    CorePack::data_t  wdata_out;
    CorePack::mask_t  wmask_out;

    logic [63:0] dcache_addr_safe;
    assign dcache_addr_safe = (r_exmem.we_mem || r_exmem.re_mem) ? r_exmem.alu_res : 64'h0;
    Dcache dcache(
        .clk(clk),
        .rst(rst),
        .addr_cpu(dcache_addr_safe),
        .wdata_cpu(r_exmem.mem_wdata),
        .wen_cpu(r_exmem.we_mem && r_exmem.valid),
        .wmask_cpu(mem_write_mask_exmem),
        .ren_cpu(r_exmem.re_mem && r_exmem.valid),

        .rdata_cpu(rdata_cpu),
        .hit_cpu(hit_cpu),
        .ren_mem(dcache_ren_mem),
        .wen_mem(dcache_wen_mem),
        .is_mmio_addr(is_mmio_addr),
        .raddr_out(raddr_out),
        .waddr_out(waddr_out),
        .wdata_out(wdata_out),
        .wmask_out(wmask_out),

        .rdata_in(dmem_ift.r_reply_bits.rdata),
        .wvalid_in(dmem_ift.w_reply_valid),
        .rvalid_in(dmem_ift.r_reply_valid),
        .switch_mode(trap_switch)
    );

    logic cache_stall;
    assign cache_stall =
        (r_exmem.valid && (r_exmem.we_mem || r_exmem.re_mem)) &&
        (!hit_cpu || dmem_r_outstanding || dmem_w_outstanding);



    logic pipe_en;
    // Never advance fetch PC/IFID while pipeline is stalled.
    assign pipe_en = hit_icache && !if_id_stall && !pipe_stall;

// =================================================================
    // 修正后的 PC 更新逻辑
    // =================================================================
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            pc_current <= 64'h0;
            pc_to_mem  <= 64'h0;
        end 
        else if (pipe_flush) begin
            // 跳转时强制更新
            pc_current <= pc_next;
            pc_to_mem  <= pc_next;
        end 
        else if (pipe_en) begin
            // 【核心修复】只有在命中且没被阻塞时，才允许 PC 变到下一条 (0x4 -> 0x8)
            pc_to_mem  <= pc_current;
            pc_current <= pc_next;
        end
        // 如果 pipe_en 为 0，pc_current 会保持不变，实现原地踏步
    end

endmodule
