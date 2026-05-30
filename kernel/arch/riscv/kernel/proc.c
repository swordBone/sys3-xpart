#include <inttypes.h>
#include <mm.h>
#include <private_kdefs.h>
#include <proc.h>
#include <printk.h>
#include <stdlib.h>
#include <string.h>
#include <vm.h>

#define SSTATUS_SPIE (1UL << 5)
#define SSTATUS_SUM (1UL << 18)

#define SATP_MODE_SV39 (8UL << 60)

static struct task_struct *task[NR_TASKS];
static struct task_struct *idle;
static int nr_tasks;
struct task_struct *current;

extern uint64_t swapper_pg_dir[];
extern char _suapp[];
extern char _euapp[];

void __dummy(void);
void ret_from_fork(void);
void __switch_to(struct task_struct *prev, struct task_struct *next);

struct vm_area_struct *find_vma(struct mm_struct *mm, void *va) {
  if (!mm) {
    return NULL;
  }

  uint64_t addr = (uint64_t)va;
  for (struct vm_area_struct *vma = mm->mmap; vma; vma = vma->vm_next) {
    if ((uint64_t)vma->vm_start <= addr && addr < (uint64_t)vma->vm_end) {
      return vma;
    }
  }
  return NULL;
}

void *do_mmap(struct mm_struct *mm, void *va, size_t len, unsigned flags) {
  struct vm_area_struct *vma = (struct vm_area_struct *)alloc_page();
  memset(vma, 0, PGSIZE);
  vma->vm_mm = mm;
  vma->vm_start = va;
  vma->vm_end = (void *)((uint64_t)va + len);
  vma->vm_flags = flags;

  if (!mm->mmap || (uint64_t)va < (uint64_t)mm->mmap->vm_start) {
    vma->vm_next = mm->mmap;
    if (mm->mmap) {
      mm->mmap->vm_prev = vma;
    }
    mm->mmap = vma;
    return va;
  }

  struct vm_area_struct *prev = mm->mmap;
  while (prev->vm_next && (uint64_t)prev->vm_next->vm_start < (uint64_t)va) {
    prev = prev->vm_next;
  }
  vma->vm_next = prev->vm_next;
  vma->vm_prev = prev;
  if (vma->vm_next) {
    vma->vm_next->vm_prev = vma;
  }
  prev->vm_next = vma;
  return va;
}

static void init_user_pagetable(struct task_struct *p) {
  uint64_t uapp_size = (uint64_t)(_euapp - _suapp);

  uint64_t *pgd = (uint64_t *)alloc_page();
  memset(pgd, 0, PGSIZE);
  memcpy(pgd, swapper_pg_dir, PGSIZE);

  p->pgd = pgd;
  p->mm = (struct mm_struct *)alloc_page();
  memset(p->mm, 0, PGSIZE);
  do_mmap(p->mm, (void *)USER_START, uapp_size, VM_READ | VM_WRITE | VM_EXEC);
  do_mmap(p->mm, (void *)(USER_END - PGSIZE), PGSIZE,
          VM_READ | VM_WRITE | VM_ANON);
}

static struct mm_struct *copy_mm(struct mm_struct *old) {
  struct mm_struct *new = (struct mm_struct *)alloc_page();
  memset(new, 0, PGSIZE);
  for (struct vm_area_struct *vma = old->mmap; vma; vma = vma->vm_next) {
    do_mmap(new, vma->vm_start,
            (uint64_t)vma->vm_end - (uint64_t)vma->vm_start, vma->vm_flags);
  }
  return new;
}

static void copy_user_pages_cow(struct task_struct *child) {
  for (struct vm_area_struct *vma = current->mm->mmap; vma; vma = vma->vm_next) {
    for (uint64_t va = PGROUNDDOWN((uint64_t)vma->vm_start);
         va < PGROUNDUP((uint64_t)vma->vm_end); va += PGSIZE) {
      uint64_t *parent_pte = walk_page_table(current->pgd, (void *)va, 0);
      if (!parent_pte || !(*parent_pte & PTE_V)) {
        continue;
      }

      uint64_t pa = ((*parent_pte >> PTE_PPN_SHIFT) << 12);
      uint64_t perm = *parent_pte & (PTE_R | PTE_W | PTE_X | PTE_U | PTE_A | PTE_D | PTE_S);
      ref_page((void *)PA2VA(pa));

      perm = (perm & ~PTE_W) | PTE_S;
      create_mapping(current->pgd, (void *)va, (void *)pa, PGSIZE, perm);
      create_mapping(child->pgd, (void *)va, (void *)pa, PGSIZE, perm);
    }
  }
  asm volatile("sfence.vma zero, zero" ::: "memory");
}

void task_init(void) {
  srand(2025);

  idle = (struct task_struct *)alloc_page();
  memset(idle, 0, PGSIZE);
  idle->state = TASK_RUNNING;
  idle->pid = 0;
  idle->priority = 0;
  idle->counter = 0;
  idle->pgd = swapper_pg_dir;
  current = idle;
  task[0] = idle;
  nr_tasks = 1;

#define PFH1 1001
#define PFH2 1002
#define FORK1 1101
#define FORK2 1102
#define FORK3 1103
#define FORK4 1104
#ifndef USER_MAIN
#define USER_MAIN PFH1
#endif
  int init_tasks = (USER_MAIN == PFH1 || USER_MAIN == PFH2) ? 5 : 2;

  for (int i = 1; i < init_tasks; i++) {
    struct task_struct *p = (struct task_struct *)alloc_page();
    memset(p, 0, PGSIZE);
    p->state = TASK_RUNNING;
    p->pid = i;
    p->priority = (rand() % (PRIORITY_MAX - PRIORITY_MIN + 1)) + PRIORITY_MIN;
    p->counter = 0;
    p->thread.ra = (uint64_t)__dummy;
    p->thread.sp = (uint64_t)p + PGSIZE;
    p->thread.sepc = USER_START;
    p->thread.sstatus = SSTATUS_SPIE | SSTATUS_SUM;
    p->thread.sscratch = USER_END;
    p->thread.stval = 0;
    p->thread.scause = 0;

    init_user_pagetable(p);
    task[i] = p;
    nr_tasks++;
  }

  printk("...task_init done!\n");
}

void do_timer(void) {
  if (current->counter > 0) {
    current->counter--;
    if (current->counter == 0) {
      schedule();
    }
  } else {
    schedule();
  }
}

void schedule(void) {
  struct task_struct *p = task[0];
  for (int i = 1; i < nr_tasks; i++) {
    if (task[i] && task[i]->counter > p->counter) {
      p = task[i];
    }
  }
  if (p->counter == 0) {
    for (int i = 1; i < nr_tasks; i++) {
      if (!task[i]) {
        continue;
      }
      task[i]->counter = task[i]->priority;
      printk("SET [PID = %" PRIu64 ", PRIORITY = %" PRIu64 ", COUNTER = %" PRIu64 "]\n",
             task[i]->pid, task[i]->priority, task[i]->counter);
    }
    schedule();
    return;
  }
  switch_to(p);
}

void switch_to(struct task_struct *next) {
  if (current == next) {
    return;
  }

  printk("switch to [PID = %lu, PRIORITY = %ld, COUNTER = %ld]\n",
         next->pid, next->priority, next->counter);
  struct task_struct *prev = current;
  current = next;
  __switch_to(prev, next);
}

long do_fork(struct pt_regs *regs) {
  if (nr_tasks >= NR_TASKS) {
    return -1;
  }

  struct task_struct *child = (struct task_struct *)alloc_page();
  memcpy(child, current, PGSIZE);

  uint64_t regs_offset = (uint64_t)regs - (uint64_t)current;
  struct pt_regs *child_regs = (struct pt_regs *)((uint64_t)child + regs_offset);
  child_regs->x[10] = 0;
  child_regs->sepc += 4;

  child->pid = nr_tasks;
  child->priority = (rand() % (PRIORITY_MAX - PRIORITY_MIN + 1)) + PRIORITY_MIN;
  child->counter = 0;
  child->thread.ra = (uint64_t)ret_from_fork;
  child->thread.sp = (uint64_t)child_regs;
  child->thread.sscratch = child_regs->x[2];

  child->pgd = (pagetable_t)alloc_page();
  memset(child->pgd, 0, PGSIZE);
  memcpy(child->pgd, swapper_pg_dir, PGSIZE);
  child->mm = copy_mm(current->mm);
  copy_user_pages_cow(child);

  task[nr_tasks] = child;
  nr_tasks++;

  printk("do_fork: %lu -> %lu\n", current->pid, child->pid);
  return (long)child->pid;
}
