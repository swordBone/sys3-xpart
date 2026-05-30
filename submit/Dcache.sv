`include "Define.vh"
`include "core_struct.vh"

module Dcache #(
    parameter integer ADDR_WIDTH = 64,
    parameter integer DATA_WIDTH = 64,
    parameter integer BANK_NUM   = 4,
    parameter integer CAPACITY   = 1024
) (
    input                     clk,
    input                     rst,
    input   CorePack::addr_t  addr_cpu,
    input   CorePack::data_t  wdata_cpu,
    input                     wen_cpu,
    input   CorePack::mask_t  wmask_cpu,
    input                     ren_cpu,

    output  CorePack::data_t  rdata_cpu,
    output                    hit_cpu,
    output                    ren_mem,
    output                    wen_mem,
    output                    is_mmio_addr,

    output  CorePack::addr_t  raddr_out,
    output  CorePack::addr_t  waddr_out,
    output  CorePack::data_t  wdata_out,
    output  CorePack::mask_t  wmask_out,
    input   CorePack::data_t  rdata_in,
    input                     wvalid_in,
    input                     rvalid_in,
    input                     switch_mode
);
    import CorePack::*;

    logic mem_rom, mem_buffer, mem_ddr, is_mem;
    logic mmio_mtime, mmio_mtimcmp, mmio_uart, is_mmio;
    logic mmio_uart_state_read, mmio_uart_lsr_read, mmio_uart_ready_read;
    logic mmio_uart_data_write, mmio_mtime_read, mmio_mtimcmp_read, mmio_mtimcmp_write;
    data_t mtime_shadow;
    logic done_hold;
    data_t read_hold;
    wire special_mmio_read;
    wire special_mmio_write;

    assign mem_rom = addr_cpu < (`ROM_BASE + `ROM_LEN);
    assign mem_buffer = (`BUFFER_BASE <= addr_cpu) & (addr_cpu < (`BUFFER_BASE + `BUFFER_LEN));
    assign mem_ddr = (`DDR_BASE <= addr_cpu) & (addr_cpu < (`DDR_BASE + `DDR_LEN));
    assign is_mem = mem_rom | mem_buffer | mem_ddr;

    assign mmio_mtime = (`MTIME_BASE <= addr_cpu) & ((`MTIME_BASE + `MTIME_LEN) > addr_cpu);
    assign mmio_mtimcmp = (`MTIMECMP_BASE <= addr_cpu) & ((`MTIMECMP_BASE + `MTIMECMP_LEN) > addr_cpu);
    assign mmio_uart = (`UART_BASE <= addr_cpu) & ((`UART_BASE + `UART_LEN) > addr_cpu);
    assign is_mmio = mmio_mtime | mmio_mtimcmp | mmio_uart;

    assign mmio_uart_state_read = mmio_uart & ren_cpu & (addr_cpu == (`UART_BASE + 64'h1));
    assign mmio_uart_lsr_read = mmio_uart & ren_cpu & (addr_cpu == (`UART_BASE + 64'h5));
    assign mmio_uart_ready_read = mmio_uart & ren_cpu & (addr_cpu == `UART_BASE);
    assign mmio_uart_data_write = mmio_uart & wen_cpu & (addr_cpu == `UART_BASE);
    assign mmio_mtime_read = mmio_mtime & ren_cpu;
    assign mmio_mtimcmp_read = mmio_mtimcmp & ren_cpu;
    assign mmio_mtimcmp_write = mmio_mtimcmp & wen_cpu;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            mtime_shadow <= 64'b0;
            done_hold <= 1'b0;
            read_hold <= 64'b0;
        end else begin
            mtime_shadow <= mtime_shadow + 64'd1;
            if (switch_mode || done_hold) begin
                done_hold <= 1'b0;
            end else if ((wen_cpu && wvalid_in) || (ren_cpu && rvalid_in)) begin
                done_hold <= 1'b1;
                if (ren_cpu)
                    read_hold <= rdata_in;
            end
        end
    end

    assign special_mmio_read = mmio_uart_state_read | mmio_uart_lsr_read |
                               mmio_uart_ready_read | mmio_mtime_read |
                               mmio_mtimcmp_read;
    assign special_mmio_write = mmio_uart_data_write | mmio_mtimcmp_write;

    assign rdata_cpu = mmio_uart_ready_read ? 64'b0 :
                       mmio_uart_lsr_read   ? 64'h0000200000000000 :
                       mmio_uart_state_read ? 64'h0000000000000200 :
                       mmio_mtime_read      ? mtime_shadow :
                       mmio_mtimcmp_read    ? 64'b0 :
                       done_hold            ? read_hold :
                       rdata_in;

    assign hit_cpu = special_mmio_read | special_mmio_write |
                     done_hold |
                     (ren_cpu & rvalid_in) |
                     (wen_cpu & wvalid_in);

    // Dcache sees virtual addresses before MMU translation. Forward ordinary
    // accesses unconditionally and keep only locally handled MMIO requests.
    assign ren_mem = ren_cpu & !special_mmio_read & !done_hold;
    assign wen_mem = wen_cpu & !special_mmio_write & !done_hold;
    assign is_mmio_addr = is_mmio;

    assign raddr_out = addr_cpu;
    assign waddr_out = addr_cpu;
    assign wdata_out = wdata_cpu;
    assign wmask_out = wmask_cpu;

`ifdef VERILATE
    logic mmio_uart_data_write_q;
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            mmio_uart_data_write_q <= 1'b0;
        end else begin
            mmio_uart_data_write_q <= mmio_uart_data_write;
            if (mmio_uart_data_write && !mmio_uart_data_write_q)
                $write("%c", wdata_cpu[7:0]);
        end
    end
`endif

endmodule
