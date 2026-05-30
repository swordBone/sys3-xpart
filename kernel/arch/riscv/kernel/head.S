.section .text.init
    .globl _start
    .globl relocate
    .extern setup_vm
    .extern setup_vm_final
    .extern mm_init
    .extern clock_set_next_event

    .equ PGSIZE, 4096
    .equ PA2VA_OFFSET, 0xffffffdf80000000
    .equ SATP_MODE_SV39, (8 << 60)

_start:
    la sp, boot_stack_top

    call setup_vm
    call relocate

    call mm_init
    call setup_vm_final

    la t0, _traps
    csrw stvec, t0

    li t0, 1 << 5
    csrs sie, t0

    call clock_set_next_event

    call start_kernel

1:
    j 1b

relocate:
    li t0, PA2VA_OFFSET
    add ra, ra, t0
    add sp, sp, t0

    la t1, early_pgtbl
    srli t1, t1, 12
    li t0, SATP_MODE_SV39
    or t1, t1, t0
    csrw satp, t1

    sfence.vma zero, zero
    fence.i

    ret

.section .bss.stack
    .align 12
boot_stack:
    .space PGSIZE
boot_stack_top:
