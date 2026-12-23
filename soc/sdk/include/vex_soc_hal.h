#ifndef VEX_SOC_HAL_H
#define VEX_SOC_HAL_H

#include <stdint.h>
#include <stddef.h>

/* 默认系统主频（编译时可通过 -DSOC_CLK_HZ=... 覆盖） */
#ifndef SOC_CLK_HZ
#define SOC_CLK_HZ      125000000ULL
#endif

/* ---- 片上 MMIO 寄存器映射（基址 0xF000_0000，绕过 D-Cache）---- */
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
/* ---- 256B 突发 PSRAM DMA 寄存器（旁路 L2 直连 PSRAM 物理口）---- */
#define DMA_SRC         (*(volatile uint32_t *)(MMIO_BASE + 0x50u))
#define DMA_DST         (*(volatile uint32_t *)(MMIO_BASE + 0x54u))
#define DMA_LEN         (*(volatile uint32_t *)(MMIO_BASE + 0x58u))
#define DMA_FILL        (*(volatile uint32_t *)(MMIO_BASE + 0x5Cu))
#define DMA_CTRL        (*(volatile uint32_t *)(MMIO_BASE + 0x60u))
#define DMA_STATUS      (*(volatile uint32_t *)(MMIO_BASE + 0x64u))
#define DMA_CYCLES      (*(volatile uint32_t *)(MMIO_BASE + 0x68u))
#define DMA_RESULT      (*(volatile uint32_t *)(MMIO_BASE + 0x6Cu))
#define SIM_CTRL        (*(volatile uint32_t *)(MMIO_BASE + 0xF0u))

#define DMA_MODE_FILL     0u
#define DMA_MODE_READ_SUM 1u
#define DMA_MODE_COPY     2u

/* ---- 64-bit 硬件性能计数器 ---- */
static inline uint64_t soc_mcycle(void) {
    uint32_t hi1, lo, hi2;
    do {
        __asm__ volatile ("csrr %0, mcycleh" : "=r"(hi1));
        __asm__ volatile ("csrr %0, mcycle"  : "=r"(lo));
        __asm__ volatile ("csrr %0, mcycleh" : "=r"(hi2));
    } while (hi1 != hi2);
    return ((uint64_t)hi1 << 32) | (uint64_t)lo;
}

static inline uint64_t soc_minstret(void) {
    uint32_t hi1, lo, hi2;
    do {
        __asm__ volatile ("csrr %0, minstreth" : "=r"(hi1));
        __asm__ volatile ("csrr %0, minstret"  : "=r"(lo));
        __asm__ volatile ("csrr %0, minstreth" : "=r"(hi2));
    } while (hi1 != hi2);
    return ((uint64_t)hi1 << 32) | (uint64_t)lo;
}

/* ---- 64 KB L2 Write-Back Cache 控制 ---- */
static inline void soc_l2_flush(int invalidate) {
    L2_CTRL = invalidate ? 3u : 1u;
    while (L2_STATUS & 1u) { }
}

static inline void soc_l2_stat_reset(void) {
    L2_CTRL = 4u;
}

/* ---- 256B 突发 PSRAM DMA 辅助函数（旁路 L2，调用前后需按需刷盘/失效 L2）---- */
static inline int soc_dma_wait(void) {
    while (DMA_STATUS & 1u) { }
    return ((DMA_STATUS & 4u) == 0u) ? 0 : -1; /* bit2 = dma_err */
}

static inline int soc_dma_fill(uint32_t dst_addr, uint32_t len_bytes, uint32_t val, int inc) {
    DMA_DST  = dst_addr & 0x007FFFFCu;
    DMA_LEN  = len_bytes & 0x00FFFFFCu;
    DMA_FILL = val;
    DMA_CTRL = 1u | (DMA_MODE_FILL << 1) | (inc ? (1u << 3) : 0u);
    return soc_dma_wait();
}

static inline int soc_dma_read_sum(uint32_t src_addr, uint32_t len_bytes, uint32_t *out_xor) {
    DMA_SRC  = src_addr & 0x007FFFFCu;
    DMA_LEN  = len_bytes & 0x00FFFFFCu;
    DMA_CTRL = 1u | (DMA_MODE_READ_SUM << 1);
    int rc = soc_dma_wait();
    if (out_xor) *out_xor = DMA_RESULT;
    return rc;
}

static inline int soc_dma_copy(uint32_t src_addr, uint32_t dst_addr, uint32_t len_bytes, uint32_t *out_xor) {
    DMA_SRC  = src_addr & 0x007FFFFCu;
    DMA_DST  = dst_addr & 0x007FFFFCu;
    DMA_LEN  = len_bytes & 0x00FFFFFCu;
    DMA_CTRL = 1u | (DMA_MODE_COPY << 1);
    int rc = soc_dma_wait();
    if (out_xor) *out_xor = DMA_RESULT;
    return rc;
}

/* ---- 极简轮询串口辅助 ---- */
static inline void soc_uart_putc(char c) {
    while (UART_STATUS & 1u) { }
    UART_TXDATA = (uint32_t)(uint8_t)c;
}

static inline int soc_uart_rx_ready(void) {
    return (UART_STATUS & 2u) != 0u;
}

static inline uint8_t soc_uart_getc(void) {
    while ((UART_STATUS & 2u) == 0u) { }
    return (uint8_t)(UART_RXDATA & 0xFFu);
}

static inline void soc_uart_puts(const char *s) {
    while (*s) soc_uart_putc(*s++);
}

static inline void soc_uart_puthex(uint32_t v) {
    static const char hex[] = "0123456789ABCDEF";
    for (int i = 28; i >= 0; i -= 4) soc_uart_putc(hex[(v >> i) & 0xFu]);
}

#endif
