#include <stdint.h>
#include <sbi.h>

struct sbiret sbi_ecall(uint64_t eid, uint64_t fid,
                        uint64_t arg0, uint64_t arg1, uint64_t arg2,
                        uint64_t arg3, uint64_t arg4, uint64_t arg5) {
    struct sbiret ret;
    
    __asm__ volatile (
        "mv a7, %[eid]\n"      // 将 eid 放入 a7 寄存器
        "mv a6, %[fid]\n"      // 将 fid 放入 a6 寄存器
        "mv a0, %[arg0]\n"     // 将 arg0 放入 a0 寄存器
        "mv a1, %[arg1]\n"     // 将 arg1 放入 a1 寄存器
        "mv a2, %[arg2]\n"     // 将 arg2 放入 a2 寄存器
        "mv a3, %[arg3]\n"     // 将 arg3 放入 a3 寄存器
        "mv a4, %[arg4]\n"     // 将 arg4 放入 a4 寄存器
        "mv a5, %[arg5]\n"     // 将 arg5 放入 a5 寄存器
        "ecall\n"              // 执行 ecall 指令
        "mv %[error], a0\n"    // 将返回值 a0 存入 error
        "mv %[value], a1\n"    // 将返回值 a1 存入 value
        : [error] "=r" (ret.error), [value] "=r" (ret.value)  // 输出操作数
        : [eid] "r" (eid), [fid] "r" (fid),                   // 输入操作数
          [arg0] "r" (arg0), [arg1] "r" (arg1),
          [arg2] "r" (arg2), [arg3] "r" (arg3),
          [arg4] "r" (arg4), [arg5] "r" (arg5)
        : "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "memory"  // 破坏的寄存器
    );
    
    return ret;
}
