#include <string.h>

void *memset(void *restrict dst, int c, size_t n) {
    unsigned char *p = dst;
    unsigned char value = (unsigned char)c;
    
    for (size_t i = 0; i < n; i++) {
        p[i] = value;
    }
    
    return dst;
}

void *memcpy(void *restrict dst, const void *restrict src, size_t n) {
    unsigned char *d = dst;
    const unsigned char *s = src;

    for (size_t i = 0; i < n; i++) {
        d[i] = s[i];
    }

    return dst;
}

size_t strlen(const char *s) {
    size_t len = 0;

    while (s[len] != '\0') {
        len++;
    }

    return len;
}

size_t strnlen(const char *restrict s, size_t maxlen) {
    size_t len = 0;
    
    while (len < maxlen && s[len] != '\0') {
        len++;
    }
    
    return len;
}
