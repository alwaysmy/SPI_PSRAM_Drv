/*=============================================================================================
 * 05_dma_bench : 256B 突发 AXI4 PSRAM DMA 满速实板基准例程（旁路 L2 直连 131.25 MHz PSRAM）
 * 测试项：
 *   1. 4 MiB DMA FILL (inc=1, 256B 突发 4-in-flight) -> 测写带宽 + 软件预期 XOR 计算
 *   2. 4 MiB DMA READ_SUM (256B 突发 2-in-flight)    -> 测读带宽 + 校验硬件 XOR
 *   3. 3.5 MiB DMA COPY (0x8004_0000 -> 0x803C_0000) -> 测并发拷贝带宽与总线总吞吐 + 目的区回读校验
 *   4. CPU <-> DMA L2 刷盘/失效一致性验证（含非 256B 对齐尾块 4,100 B = 16×256 + 4 B）
 *=============================================================================================*/
#include "vex_soc_hal.h"
#include "vex_soc_fmt.h"

#define DMA_BUF_A    0x80040000u  /* 4 MiB 区域 A: [0x8004_0000, 0x8044_0000) */
#define DMA_BUF_B    0x803C0000u  /* 3.5 MiB 区域 B: [0x803C_0000, 0x8074_0000)（与 3.5 MiB 区域 A 零重叠） */
#define DMA_LEN_4M   (4u * 1024u * 1024u)
#define DMA_LEN_3P5M (3584u * 1024u)  /* 3.5 MiB = 3,670,016 B */
#define DMA_TAIL_A   0x80750000u
#define DMA_TAIL_B   0x80760000u
#define DMA_TAIL_LEN 4100u            /* 16 × 256 B + 4 B */

/* 驱逐 16 KB (1-way 或 2-way) L1 D-Cache（顺序读 32 KB 安全区），配合 soc_l2_flush(1) 保证 CPU 绕过全部片上缓存读物理 PSRAM */
static void flush_all_caches(void) {
    __asm__ volatile ("fence.i" ::: "memory");
    soc_l2_flush(1);
    volatile uint32_t *ev = (volatile uint32_t *)0x80780000u;
    uint32_t sink = 0u;
    for (uint32_t i = 0; i < 512u; i++) sink ^= ev[i * 16u];
    (void)sink;
}

/* 计算连续递增字序列 [base, base + n - 1] 的 XOR（O(1) 解析公式） */
static uint32_t xor_0_to_n(uint32_t n) {
    switch (n & 3u) {
        case 0u: return n;
        case 1u: return 1u;
        case 2u: return n + 1u;
        default: return 0u;
    }
}

static uint32_t xor_range(uint32_t base, uint32_t count) {
    if (count == 0u) return 0u;
    uint32_t end = base + count - 1u;
    return (base == 0u) ? xor_0_to_n(end) : (xor_0_to_n(end) ^ xor_0_to_n(base - 1u));
}

static void print_dma_line(const char *tag, uint32_t bytes, uint32_t cyc, int is_copy, int ok) {
    uint64_t clk_mhz = SOC_CLK_HZ / 1000000ULL;
    /* MB/s * 100 = bytes * clk_mhz * 100 / cyc */
    uint64_t mbs_x100 = (cyc > 0u) ? soc_udiv64((uint64_t)bytes * clk_mhz * 100ULL, (uint64_t)cyc) : 0ULL;
    uint64_t us_x100  = soc_udiv64((uint64_t)cyc * 100ULL, clk_mhz);
    soc_uart_puts("  ");
    soc_uart_puts(tag);
    soc_uart_puts(" : ");
    soc_uart_puts(ok ? "PASS" : "FAIL");
    soc_uart_puts(" | cyc=");
    soc_put_u64(cyc);
    soc_uart_puts(" | time=");
    soc_put_fixed2(us_x100);
    soc_uart_puts(" us | rate=");
    soc_put_fixed2(mbs_x100);
    soc_uart_puts(" MB/s");
    if (is_copy) {
        soc_uart_puts(" (bus=");
        soc_put_fixed2(mbs_x100 * 2ULL);
        soc_uart_puts(" MB/s)");
    }
    soc_uart_puts("\n");
}

int app_main(void) {
    soc_uart_puts("\n=== [05_DMA_BENCH] 256B-Burst AXI4 PSRAM DMA @ 125 MHz (Bypass L2) ===\n");
    int all_ok = 1;

    /* 启动前刷盘并失效 L2，防止旧脏行覆盖 DMA 区域 */
    soc_l2_flush(1);

    /* 1. 4 MiB DMA FILL (inc=1) */
    const uint32_t seed_4m = 0x10000000u;
    const uint32_t exp_xor_4m = xor_range(seed_4m, DMA_LEN_4M >> 2);
    int rc = soc_dma_fill(DMA_BUF_A, DMA_LEN_4M, seed_4m, 1);
    uint32_t cyc_fill = DMA_CYCLES;
    int ok1 = (rc == 0);
    print_dma_line("DMA FILL 4MiB  ", DMA_LEN_4M, cyc_fill, 0, ok1);
    all_ok &= ok1;

    /* 2. 4 MiB DMA READ_SUM */
    uint32_t got_xor_4m = 0u;
    rc = soc_dma_read_sum(DMA_BUF_A, DMA_LEN_4M, &got_xor_4m);
    uint32_t cyc_read = DMA_CYCLES;
    int ok2 = (rc == 0) && (got_xor_4m == exp_xor_4m);
    print_dma_line("DMA READ 4MiB  ", DMA_LEN_4M, cyc_read, 0, ok2);
    all_ok &= ok2;

    /* 3. 3.5 MiB DMA COPY (DMA_BUF_A -> DMA_BUF_B) + 目的区 READ_SUM 复核 */
    const uint32_t exp_xor_3p5m = xor_range(seed_4m, DMA_LEN_3P5M >> 2);
    uint32_t copy_xor = 0u, verify_xor = 0u;
    rc = soc_dma_copy(DMA_BUF_A, DMA_BUF_B, DMA_LEN_3P5M, &copy_xor);
    uint32_t cyc_copy = DMA_CYCLES;
    int rc_v = soc_dma_read_sum(DMA_BUF_B, DMA_LEN_3P5M, &verify_xor);
    int ok3 = (rc == 0) && (rc_v == 0) && (copy_xor == exp_xor_3p5m) && (verify_xor == exp_xor_3p5m);
    print_dma_line("DMA COPY 3.5MiB", DMA_LEN_3P5M, cyc_copy, 1, ok3);
    all_ok &= ok3;

    /* 4. CPU <-> DMA 缓存一致性 + 非 256B 对齐尾块 (4,100 B) 校验 */
    volatile uint32_t *cpu_src = (volatile uint32_t *)DMA_TAIL_A;
    volatile uint32_t *cpu_dst = (volatile uint32_t *)DMA_TAIL_B;
    const uint32_t nwords_tail = DMA_TAIL_LEN >> 2;
    uint32_t tail_exp = 0u;
    for (uint32_t i = 0; i < nwords_tail; i++) {
        uint32_t v = 0xC0DE0000u ^ (i * 0x01030507u);
        cpu_src[i] = v;
        tail_exp ^= v;
    }
    /* CPU 写完后必须先 fence.i 刷出 L1 WB 脏行至 L2，再 Clean L2 落盘到物理 PSRAM，然后由 DMA 搬运 */
    __asm__ volatile ("fence.i" ::: "memory");
    soc_l2_flush(0);
    uint32_t tail_xor = 0u;
    rc = soc_dma_copy(DMA_TAIL_A, DMA_TAIL_B, DMA_TAIL_LEN, &tail_xor);
    /* DMA 写完目的区后失效 L2 + 驱逐 L1，让 CPU 从物理 PSRAM 读回校验 */
    flush_all_caches();
    uint32_t cpu_errs = 0u;
    for (uint32_t i = 0; i < nwords_tail; i++) {
        uint32_t exp = 0xC0DE0000u ^ (i * 0x01030507u);
        if (cpu_dst[i] != exp) cpu_errs++;
    }
    /* 顺便抽检 3.5 MiB COPY 目的区首/中/尾字 */
    volatile uint32_t *b32 = (volatile uint32_t *)DMA_BUF_B;
    if (b32[0] != seed_4m) cpu_errs++;
    if (b32[(DMA_LEN_3P5M >> 3)] != (seed_4m + (DMA_LEN_3P5M >> 3))) cpu_errs++;
    if (b32[(DMA_LEN_3P5M >> 2) - 1u] != (seed_4m + (DMA_LEN_3P5M >> 2) - 1u)) cpu_errs++;

    int ok4 = (rc == 0) && (tail_xor == tail_exp) && (cpu_errs == 0u);
    soc_uart_puts("  CPU<->DMA Coh  : ");
    soc_uart_puts(ok4 ? "PASS" : "FAIL");
    soc_uart_puts(" | tail=4100B | cpu_errs=");
    soc_put_u64(cpu_errs);
    soc_uart_puts(" | xor=0x");
    soc_uart_puthex(tail_xor);
    soc_uart_puts("\n");
    all_ok &= ok4;

    soc_uart_puts(all_ok ? "  [05_DMA_BENCH] ALL PASS\n" : "  [05_DMA_BENCH] FAILED\n");
    return all_ok ? 0 : -1;
}
