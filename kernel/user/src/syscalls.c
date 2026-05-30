#include <syscalls.h>
#include <unistd.h>
#include <stdint.h>

pid_t getpid(void) {
  pid_t ret;
  asm volatile("li a7, %1\n\t"
               "ecall\n\t"
               "mv %0, a0\n\t"
               : "=r"(ret)
               : "i"(__NR_getpid)
               : "a0", "a7", "memory");
  return ret;
}

ssize_t write(int fd, const void *buf, size_t count) {
  ssize_t ret;
  register long a0 asm("a0") = fd;
  register const void *a1 asm("a1") = buf;
  register size_t a2 asm("a2") = count;
  register long a7 asm("a7") = __NR_write;

  asm volatile("ecall"
               : "+r"(a0)
               : "r"(a1), "r"(a2), "r"(a7)
               : "memory");
  ret = a0;
  return ret;
}

pid_t fork(void) {
  pid_t ret;
  asm volatile("li a7, %1\n\t"
               "ecall\n\t"
               "mv %0, a0\n\t"
               : "=r"(ret)
               : "i"(__NR_clone)
               : "a0", "a7", "memory");
  return ret;
}
