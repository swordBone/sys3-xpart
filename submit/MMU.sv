`include "core_struct.vh"
`include "csr_struct.vh"
`include "mem_ift.vh"

module MmuPort #(
    parameter bit IS_INST = 1'b0
)(
    input  logic clk,
    input  logic rst,
    input  CorePack::data_t satp,
    input  logic [1:0] priv,
    input  logic switch_mode,
    input  CorePack::data_t fault_pc,
    output CsrPack::ExceptPack except_o,

    Mem_ift.Slave  core_ift,
    Mem_ift.Master mem_ift
);
    import CorePack::*;
    import CsrPack::*;

    typedef enum logic [2:0] {
        S_IDLE,
        S_DIRECT,
        S_PTW_REQ,
        S_PTW_RESP,
        S_ACCESS,
        S_FAULT
    } state_t;

    state_t state;
    logic is_write;
    data_t va_reg;
    data_t wdata_reg;
    mask_t wmask_reg;
    logic [1:0] level;
    data_t pte_addr;
    data_t leaf_pte;
    data_t pa_reg;
    ExceptPack except_reg;
    logic access_sent;
    logic tlb_valid;
    data_t tlb_satp;
    data_t tlb_pte;
    logic [1:0] tlb_level;
    logic [26:0] tlb_vpn;

    wire paging_on = (satp[63:60] == 4'h8) && (priv != 2'b11);
    wire core_read_req = core_ift.r_request_valid;
    wire core_write_req = core_ift.w_request_valid;
    wire core_req = core_read_req || core_write_req;
    wire [63:0] core_addr = core_write_req ? core_ift.w_request_bits.waddr
                                           : core_ift.r_request_bits.raddr;

    wire req_fire = mem_ift.r_request_valid && mem_ift.r_request_ready;
    wire resp_fire = mem_ift.r_reply_valid && mem_ift.r_reply_ready;
    wire wreq_fire = mem_ift.w_request_valid && mem_ift.w_request_ready;
    wire wresp_fire = mem_ift.w_reply_valid && mem_ift.w_reply_ready;
    wire access_done = is_write ? wresp_fire : resp_fire;

    function automatic logic [8:0] vpn(input data_t va, input logic [1:0] lvl);
        case (lvl)
            2'd2: return va[38:30];
            2'd1: return va[29:21];
            default: return va[20:12];
        endcase
    endfunction

    function automatic data_t pte_next_addr(input data_t pte, input data_t va, input logic [1:0] next_level);
        return {8'b0, pte[53:10], 12'b0} + {52'b0, vpn(va, next_level), 3'b0};
    endfunction

    function automatic data_t leaf_pa(input data_t pte, input data_t va, input logic [1:0] lvl);
        case (lvl)
            2'd2: return {{8{1'b0}}, pte[53:28], va[29:0]};
            2'd1: return {{8{1'b0}}, pte[53:19], va[20:0]};
            default: return {{8{1'b0}}, pte[53:10], va[11:0]};
        endcase
    endfunction

    function automatic logic pte_invalid(input data_t pte);
        return !pte[0] || (!pte[1] && pte[2]);
    endfunction

    function automatic logic pte_leaf(input data_t pte);
        return pte[1] || pte[3];
    endfunction

    function automatic logic perm_fault(input data_t pte, input logic write_req);
        logic user_fault;
        logic op_fault;
        begin
            user_fault = (priv == 2'b00) && !pte[4];
            if (IS_INST) begin
                op_fault = !pte[3];
            end else if (write_req) begin
                op_fault = !pte[2];
            end else begin
                op_fault = !pte[1];
            end
            return user_fault || op_fault;
        end
    endfunction

    function automatic data_t fault_cause(input logic write_req);
        if (IS_INST) return 64'd12;
        return write_req ? 64'd15 : 64'd13;
    endfunction

    function automatic logic tlb_match(input data_t va);
        case (tlb_level)
            2'd2: return tlb_vpn[26:18] == va[38:30];
            2'd1: return tlb_vpn[26:9] == va[38:21];
            default: return tlb_vpn == va[38:12];
        endcase
    endfunction

    wire tlb_hit = tlb_valid && (tlb_satp == satp) && tlb_match(core_addr);

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            state <= S_IDLE;
            is_write <= 1'b0;
            va_reg <= '0;
            wdata_reg <= '0;
            wmask_reg <= '0;
            level <= 2'd2;
            pte_addr <= '0;
            leaf_pte <= '0;
            pa_reg <= '0;
            except_reg <= '{except: 1'b0, epc: '0, ecause: '0, etval: '0};
            access_sent <= 1'b0;
            tlb_valid <= 1'b0;
            tlb_satp <= '0;
            tlb_pte <= '0;
            tlb_level <= 2'd0;
            tlb_vpn <= '0;
        end else begin
            if (switch_mode) begin
                state <= S_IDLE;
                except_reg.except <= 1'b0;
                access_sent <= 1'b0;
                tlb_valid <= 1'b0;
            end else begin
                case (state)
                    S_IDLE: begin
                        except_reg.except <= 1'b0;
                        access_sent <= 1'b0;
                        if (core_req) begin
                            is_write <= !IS_INST && core_write_req;
                            va_reg <= core_addr;
                            wdata_reg <= core_ift.w_request_bits.wdata;
                            wmask_reg <= core_ift.w_request_bits.wmask;
                            if (!paging_on) begin
                                if ((core_read_req && req_fire) || (core_write_req && wreq_fire))
                                    state <= S_DIRECT;
                            end else if (tlb_hit) begin
                                if (perm_fault(tlb_pte, !IS_INST && core_write_req)) begin
                                    except_reg <= '{except: 1'b1, epc: fault_pc,
                                                    ecause: fault_cause(!IS_INST && core_write_req),
                                                    etval: core_addr};
                                    state <= S_FAULT;
                                end else begin
                                    pa_reg <= leaf_pa(tlb_pte, core_addr, tlb_level);
                                    access_sent <= 1'b0;
                                    state <= S_ACCESS;
                                end
                            end else begin
                                level <= 2'd2;
                                pte_addr <= {8'b0, satp[43:0], 12'b0} + {52'b0, core_addr[38:30], 3'b0};
                                state <= S_PTW_REQ;
                            end
                        end
                    end
                    S_DIRECT: begin
                        if (access_done)
                            state <= S_IDLE;
                    end
                    S_PTW_REQ: begin
                        if (req_fire)
                            state <= S_PTW_RESP;
                    end
                    S_PTW_RESP: begin
                        if (resp_fire) begin
                            if (pte_invalid(mem_ift.r_reply_bits.rdata)) begin
                                except_reg <= '{except: 1'b1, epc: fault_pc,
                                                ecause: fault_cause(is_write), etval: va_reg};
                                state <= S_FAULT;
                            end else if (pte_leaf(mem_ift.r_reply_bits.rdata)) begin
                                if (perm_fault(mem_ift.r_reply_bits.rdata, is_write)) begin
                                    except_reg <= '{except: 1'b1, epc: fault_pc,
                                                    ecause: fault_cause(is_write), etval: va_reg};
                                    state <= S_FAULT;
                                end else begin
                                    leaf_pte <= mem_ift.r_reply_bits.rdata;
                                    pa_reg <= leaf_pa(mem_ift.r_reply_bits.rdata, va_reg, level);
                                    access_sent <= 1'b0;
                                    tlb_valid <= 1'b1;
                                    tlb_satp <= satp;
                                    tlb_pte <= mem_ift.r_reply_bits.rdata;
                                    tlb_level <= level;
                                    tlb_vpn <= va_reg[38:12];
                                    state <= S_ACCESS;
                                end
                            end else if (level == 2'd0) begin
                                except_reg <= '{except: 1'b1, epc: fault_pc,
                                                ecause: fault_cause(is_write), etval: va_reg};
                                state <= S_FAULT;
                            end else begin
                                level <= level - 2'd1;
                                pte_addr <= pte_next_addr(mem_ift.r_reply_bits.rdata, va_reg, level - 2'd1);
                                state <= S_PTW_REQ;
                            end
                        end
                    end
                    S_ACCESS: begin
                        if (!access_sent && ((is_write && wreq_fire) || (!is_write && req_fire)))
                            access_sent <= 1'b1;
                        if (access_done)
                            state <= S_IDLE;
                    end
                    S_FAULT: begin
                        except_reg.except <= 1'b1;
                    end
                    default: state <= S_IDLE;
                endcase
            end
        end
    end

    always_comb begin
        core_ift.r_request_ready = 1'b0;
        core_ift.r_reply_valid = 1'b0;
        core_ift.r_reply_bits.rdata = '0;
        core_ift.r_reply_bits.rresp = '0;
        core_ift.w_request_ready = 1'b0;
        core_ift.w_reply_valid = 1'b0;
        core_ift.w_reply_bits.bresp = '0;

        mem_ift.r_request_valid = 1'b0;
        mem_ift.r_request_bits.raddr = '0;
        mem_ift.r_reply_ready = 1'b0;
        mem_ift.w_request_valid = 1'b0;
        mem_ift.w_request_bits.waddr = '0;
        mem_ift.w_request_bits.wdata = '0;
        mem_ift.w_request_bits.wmask = '0;
        mem_ift.w_reply_ready = 1'b0;

        case (state)
            S_IDLE: begin
                if (core_req && !paging_on) begin
                    mem_ift.r_request_valid = core_ift.r_request_valid;
                    mem_ift.r_request_bits = core_ift.r_request_bits;
                    mem_ift.w_request_valid = core_ift.w_request_valid;
                    mem_ift.w_request_bits = core_ift.w_request_bits;
                    core_ift.r_request_ready = mem_ift.r_request_ready;
                    core_ift.w_request_ready = mem_ift.w_request_ready;
                end
            end
            S_DIRECT: begin
                core_ift.r_reply_valid = mem_ift.r_reply_valid;
                core_ift.r_reply_bits = mem_ift.r_reply_bits;
                mem_ift.r_reply_ready = core_ift.r_reply_ready;
                core_ift.w_reply_valid = mem_ift.w_reply_valid;
                core_ift.w_reply_bits = mem_ift.w_reply_bits;
                mem_ift.w_reply_ready = core_ift.w_reply_ready;
            end
            S_PTW_REQ: begin
                mem_ift.r_request_valid = 1'b1;
                mem_ift.r_request_bits.raddr = pte_addr;
            end
            S_PTW_RESP: begin
                mem_ift.r_reply_ready = 1'b1;
            end
            S_ACCESS: begin
                if (is_write) begin
                    mem_ift.w_request_valid = !access_sent;
                    mem_ift.w_request_bits.waddr = pa_reg;
                    mem_ift.w_request_bits.wdata = wdata_reg;
                    mem_ift.w_request_bits.wmask = wmask_reg;
                    core_ift.w_request_ready = !access_sent && mem_ift.w_request_ready;
                    core_ift.w_reply_valid = mem_ift.w_reply_valid;
                    core_ift.w_reply_bits = mem_ift.w_reply_bits;
                    mem_ift.w_reply_ready = core_ift.w_reply_ready;
                end else begin
                    mem_ift.r_request_valid = !access_sent;
                    mem_ift.r_request_bits.raddr = pa_reg;
                    core_ift.r_request_ready = !access_sent && mem_ift.r_request_ready;
                    core_ift.r_reply_valid = mem_ift.r_reply_valid;
                    core_ift.r_reply_bits = mem_ift.r_reply_bits;
                    mem_ift.r_reply_ready = core_ift.r_reply_ready;
                end
            end
            S_FAULT: begin
                core_ift.r_request_ready = !is_write;
                core_ift.w_request_ready = is_write;
            end
            default: begin
            end
        endcase
    end

    assign except_o = except_reg;

endmodule

module MMU(
    input clk,
    input rst,
    input CorePack::data_t satp,
    input [1:0] priv,
    input switch_mode,
    input CorePack::data_t pc_if,
    input CorePack::data_t pc_mem,

    output CsrPack::ExceptPack except_mmu,

    Mem_ift.Slave core_imem_ift,
    Mem_ift.Slave core_dmem_ift,

    Mem_ift.Master mem_imem_ift,
    Mem_ift.Master mem_dmem_ift
);
    CsrPack::ExceptPack except_imem;
    CsrPack::ExceptPack except_dmem;

    MmuPort #(.IS_INST(1'b1)) imem_port (
        .clk(clk),
        .rst(rst),
        .satp(satp),
        .priv(priv),
        .switch_mode(switch_mode),
        .fault_pc(pc_if),
        .except_o(except_imem),
        .core_ift(core_imem_ift),
        .mem_ift(mem_imem_ift)
    );

    MmuPort #(.IS_INST(1'b0)) dmem_port (
        .clk(clk),
        .rst(rst),
        .satp(satp),
        .priv(priv),
        .switch_mode(switch_mode),
        .fault_pc(pc_mem),
        .except_o(except_dmem),
        .core_ift(core_dmem_ift),
        .mem_ift(mem_dmem_ift)
    );

    assign except_mmu = except_dmem.except ? except_dmem : except_imem;

endmodule
