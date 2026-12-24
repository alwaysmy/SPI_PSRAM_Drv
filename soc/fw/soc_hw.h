#ifndef SOC_HW_H
#define SOC_HW_H

#include <stdint.h>
#include <stddef.h>

#ifndef SYS_CLK_HZ
#define SYS_CLK_HZ      100000000ULL
#endif
#define SYS_CLK_MHZ     (SYS_CLK_HZ / 1000000ULL)

#define UART16550_BASE  0x10000000u
#define UART16550_RBR   (*(volatile uint8_t  *)(UART16550_BASE + 0x00u))
#define UART16550_THR   (*(volatile uint8_t  *)(UART16550_BASE + 0x00u))
#define UART16550_LSR   (*(volatile uint8_t  *)(UART16550_BASE + 0x05u))

#define MMIO_BASE       0xF0000000u
#define UART_TXDATA     (*(volatile uint32_t *)(MMIO_BASE + 0x00u))
#define UART_STATUS     (*(volatile uint32_t *)(MMIO_BASE + 0x04u))
#define UART_RXDATA     (*(volatile uint32_t *)(MMIO_BASE + 0x08u))
#define PSRAM_STATUS    (*(volatile uint32_t *)(MMIO_BASE + 0x10u))
#define CYCLE_LO        (*(volatile uint32_t *)(MMIO_BASE + 0x14u))
#define CYCLE_HI        (*(volatile uint32_t *)(MMIO_BASE + 0x18u))
#define LED_REG         (*(volatile uint32_t *)(MMIO_BASE + 0x20u))
#define L2_CTRL         (*(volatile uint32_t *)(MMIO_BASE + 0x30u))
#define L2_STATUS       (*(volatile uint32_t *)(MMIO_BASE + 0x34u))
#define L2_HITS         (*(volatile uint32_t *)(MMIO_BASE + 0x38u))
#define L2_MISSES       (*(volatile uint32_t *)(MMIO_BASE + 0x3Cu))
#define L2_WB           (*(volatile uint32_t *)(MMIO_BASE + 0x40u))
#define SIM_CTRL        (*(volatile uint32_t *)(MMIO_BASE + 0xF0u))

static inline void l2_flush(int invalidate) {
    L2_CTRL = invalidate ? 3u : 1u;
    while (L2_STATUS & 1u) { }
}

static inline void l2_stat_reset(void) {
    L2_CTRL = 4u;
}

static inline uint64_t rd_mcycle(void) {
    uint32_t hi1, lo, hi2;
    do {
        __asm__ volatile ("csrr %0, mcycleh" : "=r"(hi1));
        __asm__ volatile ("csrr %0, mcycle"  : "=r"(lo));
        __asm__ volatile ("csrr %0, mcycleh" : "=r"(hi2));
    } while (hi1 != hi2);
    return ((uint64_t)hi1 << 32) | (uint64_t)lo;
}

static inline uint64_t rd_minstret(void) {
    uint32_t hi1, lo, hi2;
    do {
        __asm__ volatile ("csrr %0, minstreth" : "=r"(hi1));
        __asm__ volatile ("csrr %0, minstret"  : "=r"(lo));
        __asm__ volatile ("csrr %0, minstreth" : "=r"(hi2));
    } while (hi1 != hi2);
    return ((uint64_t)hi1 << 32) | (uint64_t)lo;
}

void     uart_putc(char c);
int      uart_getc(void);
void     uart_puts(const char *s);
int      soc_printf(const char *fmt, ...);
uint64_t udiv64(uint64_t n, uint64_t d);
uint64_t umod64(uint64_t n, uint64_t d);
void     print_fixed2(uint64_t val_x100);
void     evict_dcache(void);

/* Bare-metal string/mem helpers */
void    *memcpy(void *dst, const void *src, size_t n);
void    *memset(void *dst, int c, size_t n);
char    *strcpy(char *dst, const char *src);
int      strcmp(const char *a, const char *b);

/* Benchmark entry points (linked in PSRAM) */
void     run_coremark_bench(void);
void     run_dhrystone_bench(void);

#endif
