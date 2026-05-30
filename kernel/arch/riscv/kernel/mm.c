#include <mm.h>
#include <printk.h>

extern uint8_t _ekernel[];

#define PAGE_COUNT (PHY_SIZE / PGSIZE)

static struct kfreelist {
  struct kfreelist *next;
} *kfreelist;

static uint16_t ref_cnt[PAGE_COUNT];

static int valid_pfn(uint64_t pfn) {
  return pfn < PAGE_COUNT;
}

static void push_free_page(void *addr) {
  struct kfreelist *page = (void *)PGROUNDDOWN((uintptr_t)addr);
  page->next = kfreelist;
  kfreelist = page;
}

void *alloc_pages(size_t nrpages) {
  if (nrpages != 1 || !kfreelist) {
    return 0;
  }

  struct kfreelist *page = kfreelist;
  kfreelist = page->next;
  ref_cnt[PHYS2PFN(VA2PA(page))] = 1;
  return page;
}

void *alloc_page(void) {
  return alloc_pages(1);
}

void free_pages(void *addr) {
  struct kfreelist *page = (void *)PGROUNDDOWN((uintptr_t)addr);
  uint64_t pfn = PHYS2PFN(VA2PA(page));
  if (!valid_pfn(pfn)) {
    return;
  }

  ref_cnt[pfn] = 0;
  push_free_page(page);
}

int ref_page(void *va) {
  uint64_t pfn = PHYS2PFN(VA2PA(va));
  if (!valid_pfn(pfn) || ref_cnt[pfn] == 0) {
    return -1;
  }
  ++ref_cnt[pfn];
  return 0;
}

int deref_page(void *va) {
  uint64_t pfn = PHYS2PFN(VA2PA(va));
  if (!valid_pfn(pfn) || ref_cnt[pfn] == 0) {
    return -1;
  }
  if (--ref_cnt[pfn] == 0) {
    free_pages(va);
  }
  return 0;
}

void mm_init(void) {
  uint8_t *s = (void *)PGROUNDUP((uintptr_t)_ekernel);
  uint8_t *e = (void *)(PHY_END + PA2VA_OFFSET);
  for (; s + PGSIZE <= e; s += PGSIZE) {
    push_free_page(s);
  }

  printk("...mm_init done!\n");
}
