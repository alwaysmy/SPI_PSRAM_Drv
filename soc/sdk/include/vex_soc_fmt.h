#ifndef VEX_SOC_FMT_H
#define VEX_SOC_FMT_H

#include "vex_soc_hal.h"

static inline uint64_t soc_udiv64(uint64_t n, uint64_t d) {
    if (d == 0ULL) return 0ULL;
    if (n < d) return 0ULL;
    if ((n >> 32) == 0ULL && (d >> 32) == 0ULL) {
        return (uint64_t)((uint32_t)n / (uint32_t)d);
    }
    uint64_t q = 0ULL, r = 0ULL;
    for (int i = 63; i >= 0; i--) {
        r = (r << 1) | ((n >> i) & 1ULL);
        if (r >= d) {
            r -= d;
            q |= (1ULL << i);
        }
    }
    return q;
}

static inline void soc_put_u64(uint64_t v) {
    char buf[24];
    int n = 0;
    if (v == 0ULL) {
        soc_uart_putc('0');
        return;
    }
    while (v != 0ULL) {
        uint64_t q = soc_udiv64(v, 10ULL);
        buf[n++] = (char)('0' + (uint32_t)(v - q * 10ULL));
        v = q;
    }
    while (n > 0) soc_uart_putc(buf[--n]);
}

static inline void soc_put_s32(int32_t v) {
    if (v < 0) {
        soc_uart_putc('-');
        soc_put_u64((uint64_t)(-(int64_t)v));
    } else {
        soc_put_u64((uint64_t)v);
    }
}

static inline void soc_put_fixed2(uint64_t val_x100) {
    uint64_t ip = soc_udiv64(val_x100, 100ULL);
    uint32_t fp = (uint32_t)(val_x100 - ip * 100ULL);
    soc_put_u64(ip);
    soc_uart_putc('.');
    soc_uart_putc((char)('0' + (fp / 10u)));
    soc_uart_putc((char)('0' + (fp % 10u)));
}

/* 统一打印算法基准统计：总周期、总耗时(us)、单次耗时(us)、IPC、L2 命中率与校验结果 */
static inline void soc_print_bench(const char *name,
                                   uint32_t iters,
                                   uint64_t cyc,
                                   uint64_t ins,
                                   uint32_t l2_h,
                                   uint32_t l2_m,
                                   int ok) {
    /* total_us_x100 = cyc * 100_000_000 / SOC_CLK_HZ */
    uint64_t clk_mhz = SOC_CLK_HZ / 1000000ULL;
    uint64_t total_us_x100 = soc_udiv64(cyc * 100ULL, clk_mhz);
    uint64_t per_us_x100   = (iters > 0u) ? soc_udiv64(total_us_x100, (uint64_t)iters) : 0ULL;
    uint64_t ipc_x100      = (cyc > 0ULL) ? soc_udiv64(ins * 100ULL, cyc) : 0ULL;
    uint64_t l2_tot        = (uint64_t)l2_h + (uint64_t)l2_m;
    uint64_t hit_x100      = (l2_tot > 0ULL) ? soc_udiv64((uint64_t)l2_h * 10000ULL, l2_tot) : 10000ULL;

    soc_uart_puts("  ");
    soc_uart_puts(name);
    soc_uart_puts(" : ");
    soc_uart_puts(ok ? "PASS" : "FAIL");
    soc_uart_puts(" | iters=");
    soc_put_u64(iters);
    soc_uart_puts(" | cyc=");
    soc_put_u64(cyc);
    soc_uart_puts(" | total=");
    soc_put_fixed2(total_us_x100);
    soc_uart_puts(" us | per=");
    soc_put_fixed2(per_us_x100);
    soc_uart_puts(" us | IPC=");
    soc_put_fixed2(ipc_x100);
    soc_uart_puts(" | L2=");
    soc_put_fixed2(hit_x100);
    soc_uart_puts("%\n");
}

#endif
