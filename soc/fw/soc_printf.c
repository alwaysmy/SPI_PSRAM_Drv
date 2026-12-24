#include "soc_hw.h"
#include <stdarg.h>

void uart_putc(char c) {
    while ((UART16550_LSR & 0x20u) == 0u) { }
    UART16550_THR = (uint8_t)c;
}

int uart_getc(void) {
    while ((UART16550_LSR & 0x01u) == 0u) { }
    return (int)UART16550_RBR;
}

void uart_puts(const char *s) {
    while (*s) {
        uart_putc(*s++);
    }
}

uint64_t udiv64(uint64_t n, uint64_t d) {
    if (d == 0ULL) return 0ULL;
    if (n < d) return 0ULL;
    if ((n >> 32) == 0ULL && (d >> 32) == 0ULL) {
        return (uint64_t)((uint32_t)n / (uint32_t)d);
    }
    uint64_t q = 0ULL;
    uint64_t r = 0ULL;
    for (int i = 63; i >= 0; i--) {
        r = (r << 1) | ((n >> i) & 1ULL);
        if (r >= d) {
            r -= d;
            q |= (1ULL << i);
        }
    }
    return q;
}

uint64_t umod64(uint64_t n, uint64_t d) {
    if (d == 0ULL) return 0ULL;
    uint64_t q = udiv64(n, d);
    return n - q * d;
}

static void print_uint_base(uint64_t v, uint32_t base, int width, char pad, int upper) {
    char buf[24];
    int n = 0;
    const char *digs = upper ? "0123456789ABCDEF" : "0123456789abcdef";
    if (v == 0ULL) {
        buf[n++] = '0';
    } else {
        while (v != 0ULL) {
            uint64_t q = udiv64(v, base);
            uint32_t rem = (uint32_t)(v - q * base);
            buf[n++] = digs[rem];
            v = q;
        }
    }
    while (n < width) {
        uart_putc(pad);
        width--;
    }
    while (n > 0) {
        uart_putc(buf[--n]);
    }
}

void print_fixed2(uint64_t val_x100) {
    uint64_t ip = udiv64(val_x100, 100ULL);
    uint32_t fp = (uint32_t)(val_x100 - ip * 100ULL);
    print_uint_base(ip, 10u, 0, ' ', 0);
    uart_putc('.');
    uart_putc((char)('0' + (fp / 10u)));
    uart_putc((char)('0' + (fp % 10u)));
}

int soc_printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int cnt = 0;
    while (*fmt) {
        if (*fmt != '%') {
            uart_putc(*fmt++);
            cnt++;
            continue;
        }
        fmt++;
        char pad = ' ';
        int width = 0;
        int is_long = 0;
        if (*fmt == '0') { pad = '0'; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') {
            width = width * 10 + (*fmt - '0');
            fmt++;
        }
        while (*fmt == 'l') { is_long++; fmt++; }
        char c = *fmt ? *fmt++ : '\0';
        switch (c) {
            case 'd':
            case 'i': {
                int64_t sv = (is_long >= 2) ? va_arg(ap, long long)
                                            : (int64_t)va_arg(ap, int);
                if (sv < 0) {
                    uart_putc('-');
                    print_uint_base((uint64_t)(-sv), 10u, width > 0 ? width - 1 : 0, pad, 0);
                } else {
                    print_uint_base((uint64_t)sv, 10u, width, pad, 0);
                }
                break;
            }
            case 'u': {
                uint64_t uv = (is_long >= 2) ? va_arg(ap, unsigned long long)
                                             : (uint64_t)va_arg(ap, unsigned int);
                print_uint_base(uv, 10u, width, pad, 0);
                break;
            }
            case 'x':
            case 'X': {
                uint64_t uv = (is_long >= 2) ? va_arg(ap, unsigned long long)
                                             : (uint64_t)va_arg(ap, unsigned int);
                print_uint_base(uv, 16u, width, pad, c == 'X');
                break;
            }
            case 'c': {
                char ch = (char)va_arg(ap, int);
                uart_putc(ch);
                break;
            }
            case 's': {
                const char *s = va_arg(ap, const char *);
                if (!s) s = "(null)";
                uart_puts(s);
                break;
            }
            case '%':
                uart_putc('%');
                break;
            default:
                uart_putc('%');
                if (c) uart_putc(c);
                break;
        }
    }
    va_end(ap);
    return cnt;
}

void *memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    while (n--) *d++ = *s++;
    return dst;
}

void *memset(void *dst, int c, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    while (n--) *d++ = (uint8_t)c;
    return dst;
}

char *strcpy(char *dst, const char *src) {
    char *p = dst;
    while ((*p++ = *src++) != '\0') { }
    return dst;
}

int strcmp(const char *a, const char *b) {
    while (*a && (*a == *b)) {
        a++;
        b++;
    }
    return (int)(uint8_t)(*a) - (int)(uint8_t)(*b);
}
