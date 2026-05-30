.section .text.entry
    .align 4

    .equ TASK_THREAD_RA,       32
    .equ TASK_THREAD_SP,       40
    .equ TASK_THREAD_S0,       48
    .equ TASK_THREAD_SEPC,     144
    .equ TASK_THREAD_SSTATUS,  152
    .equ TASK_THREAD_SSCRATCH, 160
    .equ TASK_THREAD_STVAL,    168
    .equ TASK_THREAD_SCAUSE,   176
    .equ TASK_PGD,             184
    .equ PA2VA_OFFSET,         0xffffffdf80000000
    .equ SATP_MODE_SV39,       (8 << 60)

    .globl _traps
_traps:
    # U-mode uses its user stack. Swap to the per-task kernel stack first.
    csrrw sp, sscratch, sp

    addi sp, sp, -264
    sd x0, 0(sp)
    sd x1, 8(sp)
    sd x2, 16(sp)
    sd x3, 24(sp)
    sd x4, 32(sp)
    sd x5, 40(sp)
    sd x6, 48(sp)
    sd x7, 56(sp)
    sd x8, 64(sp)
    sd x9, 72(sp)
    sd x10, 80(sp)
    sd x11, 88(sp)
    sd x12, 96(sp)
    sd x13, 104(sp)
    sd x14, 112(sp)
    sd x15, 120(sp)
    sd x16, 128(sp)
    sd x17, 136(sp)
    sd x18, 144(sp)
    sd x19, 152(sp)
    sd x20, 160(sp)
    sd x21, 168(sp)
    sd x22, 176(sp)
    sd x23, 184(sp)
    sd x24, 192(sp)
    sd x25, 200(sp)
    sd x26, 208(sp)
    sd x27, 216(sp)
    sd x28, 224(sp)
    sd x29, 232(sp)
    sd x30, 240(sp)
    sd x31, 248(sp)

    csrr t0, sscratch
    sd t0, 16(sp)
    csrr t0, sepc
    sd t0, 256(sp)

    mv a0, sp
    csrr a1, scause
    csrr a2, stval
    call trap_handler

    .globl ret_from_fork
ret_from_fork:
    ld t0, 256(sp)
    csrw sepc, t0

    ld x1, 8(sp)
    ld x3, 24(sp)
    ld x4, 32(sp)
    ld x5, 40(sp)
    ld x6, 48(sp)
    ld x7, 56(sp)
    ld x8, 64(sp)
    ld x9, 72(sp)
    ld x10, 80(sp)
    ld x11, 88(sp)
    ld x12, 96(sp)
    ld x13, 104(sp)
    ld x14, 112(sp)
    ld x15, 120(sp)
    ld x16, 128(sp)
    ld x17, 136(sp)
    ld x18, 144(sp)
    ld x19, 152(sp)
    ld x20, 160(sp)
    ld x21, 168(sp)
    ld x22, 176(sp)
    ld x23, 184(sp)
    ld x24, 192(sp)
    ld x25, 200(sp)
    ld x26, 208(sp)
    ld x27, 216(sp)
    ld x28, 224(sp)
    ld x29, 232(sp)
    ld x30, 240(sp)
    ld x31, 248(sp)
    addi sp, sp, 264

    # Back to U-mode stack; sscratch again keeps the kernel stack.
    csrrw sp, sscratch, sp
    sret

    .globl __dummy
    .align 4
__dummy:
    csrrw sp, sscratch, sp
    sret

    .globl __switch_to
    .align 4
__switch_to:
    sd ra, TASK_THREAD_RA(a0)
    sd sp, TASK_THREAD_SP(a0)
    sd s0, TASK_THREAD_S0(a0)
    sd s1, TASK_THREAD_S0 + 8(a0)
    sd s2, TASK_THREAD_S0 + 16(a0)
    sd s3, TASK_THREAD_S0 + 24(a0)
    sd s4, TASK_THREAD_S0 + 32(a0)
    sd s5, TASK_THREAD_S0 + 40(a0)
    sd s6, TASK_THREAD_S0 + 48(a0)
    sd s7, TASK_THREAD_S0 + 56(a0)
    sd s8, TASK_THREAD_S0 + 64(a0)
    sd s9, TASK_THREAD_S0 + 72(a0)
    sd s10, TASK_THREAD_S0 + 80(a0)
    sd s11, TASK_THREAD_S0 + 88(a0)
    csrr t0, sepc
    sd t0, TASK_THREAD_SEPC(a0)
    csrr t0, sstatus
    sd t0, TASK_THREAD_SSTATUS(a0)
    csrr t0, sscratch
    sd t0, TASK_THREAD_SSCRATCH(a0)
    csrr t0, stval
    sd t0, TASK_THREAD_STVAL(a0)
    csrr t0, scause
    sd t0, TASK_THREAD_SCAUSE(a0)

    ld ra, TASK_THREAD_RA(a1)
    ld sp, TASK_THREAD_SP(a1)
    ld s0, TASK_THREAD_S0(a1)
    ld s1, TASK_THREAD_S0 + 8(a1)
    ld s2, TASK_THREAD_S0 + 16(a1)
    ld s3, TASK_THREAD_S0 + 24(a1)
    ld s4, TASK_THREAD_S0 + 32(a1)
    ld s5, TASK_THREAD_S0 + 40(a1)
    ld s6, TASK_THREAD_S0 + 48(a1)
    ld s7, TASK_THREAD_S0 + 56(a1)
    ld s8, TASK_THREAD_S0 + 64(a1)
    ld s9, TASK_THREAD_S0 + 72(a1)
    ld s10, TASK_THREAD_S0 + 80(a1)
    ld s11, TASK_THREAD_S0 + 88(a1)
    ld t0, TASK_THREAD_SEPC(a1)
    csrw sepc, t0
    ld t0, TASK_THREAD_SSTATUS(a1)
    csrw sstatus, t0
    ld t0, TASK_THREAD_SSCRATCH(a1)
    csrw sscratch, t0
    ld t0, TASK_THREAD_STVAL(a1)
    csrw stval, t0
    ld t0, TASK_THREAD_SCAUSE(a1)
    csrw scause, t0

    ld t0, TASK_PGD(a1)
    li t2, PA2VA_OFFSET
    sub t0, t0, t2
    srli t0, t0, 12
    li t1, SATP_MODE_SV39
    or t0, t0, t1
    csrw satp, t0
    sfence.vma zero, zero

    ret
