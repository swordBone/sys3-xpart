module BranchPrediction #(
    parameter DEPTH      = 32,
    parameter ADDR_WIDTH = 64,
    parameter STATE_NUM  = 2
) (
    input                   clk,
    input                   rst,
    input  [ADDR_WIDTH-1:0] pc_if,          // The current PC，for indexing the table entrance
    output                  jump_pred_if,   // BHT predict to jump or not
    output [ADDR_WIDTH-1:0] pc_target_if,   // BHT gives the predicted target PC

    // The EXE phase carries out the confirmation and correction of jumps, and the update of BHT and BTB
    input [ADDR_WIDTH-1:0] pc_exe,          
    input [ADDR_WIDTH-1:0] pc_target_exe,   // The true target jump PC, for updating BTB
    input                  is_jump_exe,     // The true jumping result，for updating BHT
    input                  inst_is_jump_exe, // The current whether a jump/branch instruction or not

    //output
    output logic           pred_mismatch_exe,  // 预测错误标志
    output logic [ADDR_WIDTH-1:0] correct_pc_exe  // 正确的PC地址
);

    localparam INDEX_BEGIN = 2;
    localparam INDEX_LEN = $clog2(DEPTH);
    localparam INDEX_END = INDEX_BEGIN + INDEX_LEN - 1;
    localparam TAG_BEGIN = INDEX_END + 1;
    localparam TAG_END = ADDR_WIDTH - 1;
    localparam TAG_LEN = TAG_END - TAG_BEGIN + 1;

    typedef logic [TAG_LEN-1:0] tag_t;
    typedef logic [INDEX_LEN-1:0] index_t;
    typedef logic [STATE_NUM-1:0] state_t;
    typedef logic [ADDR_WIDTH-1:0] addr_t;

    // ========== 分离的BTB和BHT结构 ==========
    // BTB条目：只包含tag、target和valid
    typedef struct packed {
        tag_t   tag;
        addr_t  target;     // BTB: Jump target address
        logic   valid;
    } BTBLine;
    
    // BHT条目：只包含状态位
    typedef struct packed {
        state_t state;      // BHT: State bits
    } BHTLine;
    
    BTBLine btb [DEPTH-1:0];  // BTB表
    BHTLine bht [DEPTH-1:0];  // BHT表（分离出来，便于波形观察）
    
    // ========== 调试中间信号（可以在波形图中查看） ==========
    tag_t   tag_exe;
    index_t index_exe;
    BTBLine btb_exe;
    BHTLine bht_exe;
    
    tag_t   tag_if;
    index_t index_if;
    BTBLine btb_if;
    BHTLine bht_if;
    
    logic exe_pred_jump;
    
    // 额外添加便于观察的调试信号
    state_t bht_state_exe;      // EXE阶段的BHT状态
    state_t bht_state_if;       // IF阶段的BHT状态
    logic   btb_valid_exe;      // EXE阶段BTB条目是否有效
    logic   btb_valid_if;       // IF阶段BTB条目是否有效
    logic   tag_match_exe;      // EXE阶段标签是否匹配
    logic   tag_match_if;       // IF阶段标签是否匹配
    
    integer i;  // for loop variable

    // 组合逻辑赋值
    assign tag_exe   = get_tag(pc_exe);
    assign index_exe = get_index(pc_exe);
    assign btb_exe   = btb[index_exe];
    assign bht_exe   = bht[index_exe];
    
    assign tag_if    = get_tag(pc_if);
    assign index_if  = get_index(pc_if);
    assign btb_if    = btb[index_if];
    assign bht_if    = bht[index_if];
    
    // 调试信号赋值
    assign bht_state_exe = bht_exe.state;
    assign bht_state_if  = bht_if.state;
    assign btb_valid_exe = btb_exe.valid;
    assign btb_valid_if  = btb_if.valid;
    assign tag_match_exe = btb_exe.valid && (btb_exe.tag == tag_exe);
    assign tag_match_if  = btb_if.valid && (btb_if.tag == tag_if);

    // 使用分离的BTB和BHT进行预测
    assign jump_pred_if = predict_jump(btb_if, bht_if, tag_if);
    assign pc_target_if = select_target(jump_pred_if, btb_if, pc_if);

    assign exe_pred_jump = predict_jump(btb_exe, bht_exe, tag_exe);
    
    assign pred_mismatch_exe = detect_mismatch(
        inst_is_jump_exe,
        exe_pred_jump,
        is_jump_exe,
        btb_exe.target,
        pc_target_exe
    );
    
    assign correct_pc_exe = get_correct_pc(is_jump_exe, pc_target_exe, pc_exe);
    
    // 索引和标签计算函数
    function automatic index_t get_index(
        input addr_t pc
    );
        return pc[INDEX_END:INDEX_BEGIN];
    endfunction
    
    function automatic tag_t get_tag(input addr_t pc);
        return pc[TAG_END:TAG_BEGIN];
    endfunction
    
    // 预测判断函数（使用分离的BTB和BHT）
    function automatic logic predict_jump(
        input BTBLine btb_entry,
        input BHTLine bht_entry,
        input tag_t current_tag
    );
        return btb_entry.valid && (btb_entry.tag == current_tag) && bht_entry.state[1];
    endfunction
    
    // 目标地址选择函数
    function automatic addr_t select_target(
        input logic        jump_pred,
        input BTBLine      btb_entry,
        input addr_t       current_pc
    );
        if (jump_pred)
            select_target = btb_entry.target;
        else
            select_target = current_pc + 64'd4;
    endfunction
    
    // 2-bit 饱和计数器状态转换函数
    function automatic state_t get_next_state(
        input state_t current_state, 
        input logic   actual_jump
    );
        case (current_state)
            2'b00: get_next_state = actual_jump ? 2'b01 : 2'b00; // Strong Not Taken
            2'b01: get_next_state = actual_jump ? 2'b10 : 2'b00; // Weak Not Taken
            2'b10: get_next_state = actual_jump ? 2'b11 : 2'b01; // Weak Taken
            2'b11: get_next_state = actual_jump ? 2'b11 : 2'b10; // Strong Taken
            default: get_next_state = 2'b00;
        endcase
    endfunction
    
    // 预测错误检测函数
    function automatic logic detect_mismatch(
        input logic   inst_is_jump,
        input logic   pred_jump,
        input logic   actual_jump,
        input addr_t  pred_target,
        input addr_t  actual_target
    );
        if (!inst_is_jump) 
            return 1'b0;  // 不是跳转指令，不算预测错误
        if (pred_jump != actual_jump)
            return 1'b1;  // 预测方向错误
        if (pred_jump && actual_jump && (pred_target != actual_target))
            return 1'b1;  // 预测目标错误
        return 1'b0;
    endfunction
    
    // 正确PC计算函数
    function automatic addr_t get_correct_pc(
        input logic   actual_jump,
        input addr_t  jump_target,
        input addr_t  current_pc
    );
        return actual_jump ? jump_target : (current_pc + 64'd4);
    endfunction
    
    // 新BHT条目状态初始化函数
    function automatic state_t init_new_bht_state(input logic actual_jump);
        return get_next_state(2'b00, actual_jump);
    endfunction
    
    // BTB条目更新函数
    function automatic BTBLine update_btb_entry(
        input BTBLine old_entry,
        input logic   entry_exists,
        input tag_t   new_tag,
        input addr_t  new_target
    );
        BTBLine new_entry;
        
        new_entry.valid = 1'b1;
        new_entry.tag   = new_tag;
        new_entry.target = new_target;
        
        return new_entry;
    endfunction
    
    // BHT条目更新函数
    function automatic BHTLine update_bht_entry(
        input BHTLine old_entry,
        input logic   entry_exists,
        input logic   actual_jump
    );
        BHTLine new_entry;
        
        if (entry_exists) begin
            // 已存在条目：使用当前状态更新
            new_entry.state = get_next_state(old_entry.state, actual_jump);
        end else begin
            // 新条目：从 Strong Not Taken 开始
            new_entry.state = init_new_bht_state(actual_jump);
        end
        
        return new_entry;
    endfunction
    
    // 复位初始化函数
    function automatic BTBLine get_reset_btb_entry();
        BTBLine reset_entry;
        reset_entry.valid = 1'b0;
        reset_entry.tag   = '0;
        reset_entry.target = '0;
        return reset_entry;
    endfunction
    
    function automatic BHTLine get_reset_bht_entry();
        BHTLine reset_entry;
        reset_entry.state = 2'b00;
        return reset_entry;
    endfunction

    // 时序逻辑更新 - 分别更新BTB和BHT
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            for (i = 0; i < DEPTH; i = i + 1) begin
                btb[i] <= get_reset_btb_entry();
                bht[i] <= get_reset_bht_entry();
            end
        end else if (inst_is_jump_exe) begin
            // 更新BTB（只在跳转指令时更新目标地址）
            btb[index_exe] <= update_btb_entry(
                btb_exe,
                btb_exe.valid && (btb_exe.tag == tag_exe),
                tag_exe,
                pc_target_exe
            );
            
            // 更新BHT（总是更新状态）
            bht[index_exe] <= update_bht_entry(
                bht_exe,
                btb_exe.valid && (btb_exe.tag == tag_exe),  // 使用BTB的有效性判断条目是否存在
                is_jump_exe
            );
        end
    end

endmodule