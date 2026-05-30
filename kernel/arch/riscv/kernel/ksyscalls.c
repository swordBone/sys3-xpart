#include <ksyscalls.h>
#include <proc.h>
#include <printk.h>

extern struct task_struct *current;

long sys_write(unsigned fd, const char *buf, size_t count) {
  if (fd != 1) {
    return -1;
  }

  uint64_t sstatus;
  asm volatile("csrrc %0, sstatus, %1" : "=r"(sstatus) : "r"(1UL << 1) : "memory");
  for (size_t i = 0; i < count; i++) {
    printk("%c", buf[i]);
  }
  if (sstatus & (1UL << 1)) {
    asm volatile("csrs sstatus, %0" : : "r"(1UL << 1) : "memory");
  }
  return (long)count;
}

long sys_getpid(void) {
  return (long)current->pid;
}

long sys_clone(struct pt_regs *regs) {
  return do_fork(regs);
}
