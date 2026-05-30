#include <ksyscalls.h>
#include <mm.h>
#include <printk.h>
#include <proc.h>
#include <stdint.h>
#include <string.h>
#include <syscalls.h>
#include <vm.h>

#define SCAUSE_INTERRUPT (1UL << 63)
#define SCAUSE_CODE_MASK (~SCAUSE_INTERRUPT)
#define SCAUSE_SUPERVISOR_TIMER 5
#define SCAUSE_USER_ECALL 8
#define SCAUSE_INST_PAGE_FAULT 12
#define SCAUSE_LOAD_PAGE_FAULT 13
#define SCAUSE_STORE_PAGE_FAULT 15

extern struct task_struct *current;
extern char _suapp[];
extern char _euapp[];

void clock_set_next_event(void);

static void syscall(struct pt_regs *regs) {
  switch (regs->x[17]) {
  case __NR_write:
    regs->x[10] = sys_write((unsigned)regs->x[10], (const char *)regs->x[11],
                            (size_t)regs->x[12]);
    break;
  case __NR_getpid:
    regs->x[10] = sys_getpid();
    break;
  case __NR_clone:
    regs->x[10] = sys_clone(regs);
    break;
  default:
    printk("unknown syscall: %lu\n", regs->x[17]);
    regs->x[10] = -1;
    break;
  }

  regs->sepc += 4;
}

static uint64_t vma_to_pte_perm(unsigned flags) {
  uint64_t perm = PTE_U;
  if (flags & VM_READ) {
    perm |= PTE_R;
  }
  if (flags & VM_WRITE) {
    perm |= PTE_W;
  }
  if (flags & VM_EXEC) {
    perm |= PTE_X;
  }
  return perm;
}

static int page_fault_allowed(uint64_t cause, unsigned flags) {
  if (cause == SCAUSE_INST_PAGE_FAULT) {
    return flags & VM_EXEC;
  }
  if (cause == SCAUSE_LOAD_PAGE_FAULT) {
    return flags & VM_READ;
  }
  if (cause == SCAUSE_STORE_PAGE_FAULT) {
    return flags & VM_WRITE;
  }
  return 0;
}

static const char *page_fault_name(uint64_t cause) {
  if (cause == SCAUSE_INST_PAGE_FAULT) {
    return "Instruction page fault";
  }
  if (cause == SCAUSE_LOAD_PAGE_FAULT) {
    return "Load page fault";
  }
  return "Store/AMO page fault";
}

static void do_page_fault(struct pt_regs *regs, uint64_t scause, uint64_t stval) {
  uint64_t cause = scause & SCAUSE_CODE_MASK;
  uint64_t bad_addr = stval;
  uint64_t page_va = PGROUNDDOWN(bad_addr);
  struct vm_area_struct *vma = find_vma(current->mm, (void *)bad_addr);

  printk("[S] %s; sepc = 0x%lx, stval = 0x%lx\n",
         page_fault_name(cause), regs->sepc, stval);

  if (!vma) {
    printk("[S] invalid page fault: pid = %lu, va = 0x%lx, scause = %lu\n",
           current->pid, bad_addr, scause);
    while (1)
      ;
  }

  if (!page_fault_allowed(cause, vma->vm_flags)) {
    printk("[S] permission page fault: pid = %lu, va = 0x%lx, vma_flags = 0x%x, scause = %lu\n",
           current->pid, bad_addr, vma->vm_flags, scause);
    while (1)
      ;
  }

  uint64_t *pte = walk_page_table(current->pgd, (void *)page_va, 0);
  if (cause == SCAUSE_STORE_PAGE_FAULT && pte && (*pte & PTE_V) && (*pte & PTE_S)) {
    uint64_t old_pa = ((*pte >> PTE_PPN_SHIFT) << 12);
    void *old_page = (void *)PA2VA(old_pa);
    void *new_page = alloc_page();
    memcpy(new_page, old_page, PGSIZE);
    deref_page(old_page);
    printk("vma = 0x%lx, SHARED PAGE [PID = %lu], copy 0x%lx to 0x%lx\n",
           (uint64_t)vma, current->pid, old_pa, VA2PA(new_page));
    create_mapping(current->pgd, (void *)page_va, (void *)VA2PA(new_page), PGSIZE,
                   vma_to_pte_perm(vma->vm_flags));
    asm volatile("sfence.vma zero, zero" ::: "memory");
    return;
  }

  void *page = alloc_page();
  memset(page, 0, PGSIZE);

  if (!(vma->vm_flags & VM_ANON)) {
    uint64_t uapp_size = (uint64_t)(_euapp - _suapp);
    uint64_t offset = page_va - USER_START;
    if (offset < uapp_size) {
      uint64_t copy_size = uapp_size - offset;
      if (copy_size > PGSIZE) {
        copy_size = PGSIZE;
      }
      memcpy(page, _suapp + offset, copy_size);
    }
  }

  printk("vma = 0x%lx, ", (uint64_t)vma);
  create_mapping(current->pgd, (void *)page_va, (void *)VA2PA(page), PGSIZE,
                 vma_to_pte_perm(vma->vm_flags));
  asm volatile("sfence.vma zero, zero" ::: "memory");
}

void trap_handler(struct pt_regs *regs, uint64_t scause, uint64_t stval) {
  uint64_t cause = scause & SCAUSE_CODE_MASK;

  if ((scause & SCAUSE_INTERRUPT) && cause == SCAUSE_SUPERVISOR_TIMER) {
    clock_set_next_event();
    do_timer();
    return;
  }

  if (!(scause & SCAUSE_INTERRUPT) && cause == SCAUSE_USER_ECALL) {
    syscall(regs);
    return;
  }

  if (!(scause & SCAUSE_INTERRUPT) &&
      (cause == SCAUSE_INST_PAGE_FAULT || cause == SCAUSE_LOAD_PAGE_FAULT ||
       cause == SCAUSE_STORE_PAGE_FAULT)) {
    do_page_fault(regs, scause, stval);
    return;
  }

  printk("Unhandled trap: scause = %lu, stval = 0x%lx, sepc = 0x%lx\n",
         scause, stval, regs->sepc);
  while (1)
    ;
}
