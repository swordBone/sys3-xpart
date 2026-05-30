#include <vm.h>
#include <mm.h>
#include <printk.h>
#include <string.h>

#define SATP_MODE_SV39 (8UL << 60)

#define VPN_MASK 0x1FFUL
#define PAGE_OFFSET_MASK (PGSIZE - 1)

#define LEVELS 3

extern char _stext[], _etext[];
extern char _srodata[], _erodata[];
extern char _sdata[];

// 用于 setup_vm 进行 1 GiB 的映射
uint64_t early_pgtbl[PGSIZE / 8] __attribute__((__aligned__(PGSIZE)));
// kernel page table 根目录，在 setup_vm_final 进行映射
uint64_t swapper_pg_dir[PGSIZE / 8] __attribute__((__aligned__(PGSIZE)));

void setup_vm(void) {
  // 1. 初始化阶段，页大小为 1 GiB，不使用多级页表
  // 2. 将 va 的 64 bit 作如下划分：| 63...39 | 38...30 | 29...0 |
  //    - 63...39 bit 忽略
  //    - 38...30 bit 作为 early_pgtbl 的索引
  //    - 29...0 bit 作为页内偏移，注意到 30 = 9 + 9 + 12，即我们此处只使用根页表，根页表的每个 entry 对应 1 GiB 的页
  // 3. Page Table Entry 的权限为 X W R V
  uint64_t pa = PHY_START;
  uint64_t pte = ((pa >> 30) << 28) | PTE_V | PTE_R | PTE_W | PTE_X | PTE_A | PTE_D;

  early_pgtbl[(PHY_START >> 30) & VPN_MASK] = pte;
  early_pgtbl[(VM_START >> 30) & VPN_MASK] = pte;
}

void setup_vm_final(void) {
  // No OpenSBI mapping required

  // 1. 调用 create_mapping 映射页表
  //    - kernel code: X R
  //    - kernel rodata: R
  //    - other memory: W R
  // 2. 设置 satp，将 swapper_pg_dir 作为内核页表
  create_mapping(swapper_pg_dir, _stext, (void *)VA2PA(_stext), _etext - _stext, PTE_R | PTE_X);
  create_mapping(swapper_pg_dir, _srodata, (void *)VA2PA(_srodata), _erodata - _srodata, PTE_R);
  create_mapping(swapper_pg_dir, _sdata, (void *)VA2PA(_sdata), PHY_END - VA2PA(_sdata), PTE_R | PTE_W);

  uint64_t satp = SATP_MODE_SV39 | (VA2PA(swapper_pg_dir) >> 12);
  asm volatile("csrw satp, %0" : : "r"(satp) : "memory");

  // flush TLB
  asm volatile("sfence.vma" ::: "memory");
  asm volatile("fence.i" ::: "memory");

  return;
}

void create_mapping(uint64_t pgtbl[static PGSIZE / 8], void *va, void *pa, uint64_t sz, uint64_t perm) {
  // TODO：根据 RISC-V Sv39 的要求，创建多级页表映射关系
  //
  // 物理内存需要分页
  // 创建多级页表的时候使用 alloc_page 来获取新的一页作为页表
  // 注意通过 V bit 来判断表项是否存在
  //
  // 重要：阅读手册，注意 A / D 位的设置
  uint64_t va_start = (uint64_t)va;
  uint64_t pa_start = (uint64_t)pa;
  uint64_t va_end = PGROUNDUP(va_start + sz);
  uint64_t leaf_perm = perm | PTE_V | PTE_A | PTE_D;

  for (uint64_t cur_va = PGROUNDDOWN(va_start), cur_pa = PGROUNDDOWN(pa_start);
       cur_va < va_end;
       cur_va += PGSIZE, cur_pa += PGSIZE) {
    uint64_t *table = pgtbl;

    for (int level = LEVELS - 1; level > 0; --level) {
      uint64_t index = (cur_va >> (12 + 9 * level)) & VPN_MASK;
      uint64_t pte = table[index];

      if ((pte & PTE_V) == 0) {
        uint64_t *new_table = alloc_page();
        table[index] = ((VA2PA(new_table) >> 12) << PTE_PPN_SHIFT) | PTE_V;
        pte = table[index];
      }

      table = (uint64_t *)PA2VA(((pte >> PTE_PPN_SHIFT) << 12));
    }

    uint64_t index = (cur_va >> 12) & VPN_MASK;
    table[index] = ((cur_pa >> 12) << PTE_PPN_SHIFT) | leaf_perm;
  }

  uint64_t print_pgtbl = (uint64_t)pgtbl >= VM_START ? VA2PA(pgtbl) : (uint64_t)pgtbl;
  uint64_t print_perm = va_start < USER_END ? leaf_perm : perm;
  printk("pgtbl = 0x%lx: map [0x%lx, 0x%lx) -> [0x%lx, 0x%lx), perm = 0x%lx, size = %lu\n",
         print_pgtbl, va_start, va_start + sz, pa_start, pa_start + sz, print_perm, sz);
}

uint64_t *walk_page_table(uint64_t pgtbl[static PGSIZE / 8], void *va, int alloc) {
  uint64_t cur_va = (uint64_t)va;
  uint64_t *table = pgtbl;

  for (int level = LEVELS - 1; level > 0; --level) {
    uint64_t index = (cur_va >> (12 + 9 * level)) & VPN_MASK;
    uint64_t pte = table[index];

    if ((pte & PTE_V) == 0) {
      if (!alloc) {
        return NULL;
      }
      uint64_t *new_table = alloc_page();
      memset(new_table, 0, PGSIZE);
      table[index] = ((VA2PA(new_table) >> 12) << PTE_PPN_SHIFT) | PTE_V;
      pte = table[index];
    }

    table = (uint64_t *)PA2VA(((pte >> PTE_PPN_SHIFT) << 12));
  }

  return &table[(cur_va >> 12) & VPN_MASK];
}
