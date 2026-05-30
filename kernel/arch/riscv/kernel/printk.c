#include <stdio.h>
#include <printk.h>
#include <sbi.h>

static int printk_sbi_write(FILE *restrict fp, const void *restrict buf, size_t len) {
  (void)fp;

  const char *str = buf;
  size_t written = 0;
  
  // 使用 SBI Debug Console Extension 输出每个字符
  for (size_t i = 0; i < len; i++) {
    struct sbiret ret = sbi_ecall(0x4442434e, 2, str[i], 0, 0, 0, 0, 0);
    if (ret.error != 0) {
      break;  // 如果出错，停止输出
    }
    written++;
  }
  
  return written;
}

void printk(const char *fmt, ...) {
  FILE printk_out = {
      .write = printk_sbi_write,
  };

  va_list ap;
  va_start(ap, fmt);
  vfprintf(&printk_out, fmt, ap);
  va_end(ap);
}
