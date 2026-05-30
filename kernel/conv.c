#include "conv.h"

typedef unsigned long long int size_t;
uint64_t* CONV_BASE = (uint64_t*)0x10001000L;
const size_t CONV_KERNEL_OFFSET = 0;
const size_t CONV_DATA_OFFSET = 1;
const size_t CONV_RESULT_LO_OFFSET = 0;
const size_t CONV_RESULT_HI_OFFSET = 1;
const size_t CONV_STATE_OFFSET = 2;
const unsigned char READY_MASK = 0b01;
const size_t CONV_ELEMENT_LEN = 4;

uint64_t* MISC_BASE = (uint64_t*)0x10002000L;
const size_t MISC_TIME_OFFSET = 0;

uint64_t get_time(void){
    return MISC_BASE[MISC_TIME_OFFSET];
}

void conv_compute(const uint64_t* data_array, size_t data_len, const uint64_t* kernel_array, size_t kernel_len, uint64_t* dest){
    //conv_kernel_init ——> 将参数 kernel array 写入卷积核参数队列
    for(size_t i = 0; i < kernel_len; i++) CONV_BASE[CONV_KERNEL_OFFSET] = kernel_array[i];
    //conv_compute_one_byte ——> 通过调用卷积接口，向硬件中写入要卷积的数据，并将一轮卷积得到的结果返回
    for(size_t i = 0; i < kernel_len - 1; i++) CONV_BASE[CONV_DATA_OFFSET] = 0;
    //conv_compute ——> 遍历要卷积的 data 数组，调用 conv_compute_one_byte 得到卷积的结果，将其写入到 dest 数组，不要忘记前后的零填充
    for(size_t i = 0; i < kernel_len - 1 + data_len ; i++){
        CONV_BASE[CONV_DATA_OFFSET] = i > data_len - 1 ? 0 : data_array[i];
        while((CONV_BASE[CONV_STATE_OFFSET] & READY_MASK) == 0);
        dest[i << 1] = CONV_BASE[CONV_RESULT_HI_OFFSET];
        dest[(i << 1) + 1] = CONV_BASE[CONV_RESULT_LO_OFFSET];
    }
}

void mul_compute(const uint64_t* data_array, size_t data_len, const uint64_t* kernel_array, size_t kernel_len, uint64_t* dest){
    for(size_t i = 0; i < data_len + kernel_len - 1; i++){
        uint64_t lo_result = 0, hi_result = 0;
        for(size_t j = 0; j < kernel_len; j++){
            data_val = ((i + j) < kernel_len - 1 || (i + j) >= kernel_len - 1 + data_len) ? 0 : data_array[i + j - kernel_len + 1];
            uint64_t kernel_val = kernel_array[j];
            for(size_t k = 0; k < 64; k++){
                if(kernel_val & 1){
                    uint64_t temp_lo = lo_result;
                    uint64_t temp_hi = hi_result;
                    uint64_t add_lo = data_val << k;
                    uint64_t add_hi = (k == 0) ? 0 : (data_val >> (64 - k));
                    
                    lo_result += add_lo;
                    hi_result += add_hi;
                    if(lo_result < temp_lo){
                        hi_result++;
                    }
                }
                kernel_val >>= 1;
            }
        }
        dest[i << 1] = hi_result;
        dest[(i << 1) + 1] = lo_result;
    }
}