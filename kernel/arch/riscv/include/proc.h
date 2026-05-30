#ifndef __PROC_H__
#define __PROC_H__

#include <stdint.h>
#include <stddef.h>

#define TASK_RUNNING 0

#define NR_TASKS (1 + 8)
#define PRIORITY_MIN 1
#define PRIORITY_MAX 10

#define VM_READ 0x01
#define VM_WRITE 0x02
#define VM_EXEC 0x04
#define VM_ANON 0x08

typedef uint64_t *pagetable_t;

struct pt_regs {
  uint64_t x[32];
  uint64_t sepc;
};

struct thread_struct {
  uint64_t ra;
  uint64_t sp;
  uint64_t s[12];

  uint64_t sepc;
  uint64_t sstatus;
  uint64_t sscratch;
  uint64_t stval;
  uint64_t scause;
};

struct mm_struct;

struct vm_area_struct {
  struct mm_struct *vm_mm;
  void *vm_start;
  void *vm_end;
  unsigned vm_flags;
  struct vm_area_struct *vm_prev;
  struct vm_area_struct *vm_next;
};

struct mm_struct {
  struct vm_area_struct *mmap;
};

struct task_struct {
  uint64_t pid;
  uint64_t state;
  uint64_t priority;
  uint64_t counter;

  struct thread_struct thread;

  pagetable_t pgd;
  struct mm_struct *mm;
};

struct vm_area_struct *find_vma(struct mm_struct *mm, void *va);
void *do_mmap(struct mm_struct *mm, void *va, size_t len, unsigned flags);

void task_init(void);
void do_timer(void);
void schedule(void);
void switch_to(struct task_struct *next);
long do_fork(struct pt_regs *regs);

#endif
