#include <stdint.h>
#include <private_kdefs.h>
#include <sbi.h>
#include <printk.h>

void clock_set_next_event(void) {
  // mini_sbi treats a small timer value as a relative interval.
  uint64_t next = TIMECLOCK;

  struct sbiret ret = sbi_ecall(0x54494d45, 0, next, 0, 0, 0, 0, 0);

  if (ret.error != 0) {
    printk("[ERROR] sbi_set_timer failed: error = %lu\n", ret.error);
  }
}
