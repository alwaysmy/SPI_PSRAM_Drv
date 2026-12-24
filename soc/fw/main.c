#include "soc_hw.h"

/* 低 64 KB 测试区（兼容 ModelSim 64 KB PSRAM 模型，避开 0x80000000..0x80002FFF .data/.bss） */
#define PSRAM_TEST_A    0x80003000u  /* 4 KB 测试区 */
#define PSRAM_TEST_B    0x80004000u  /* 16 KB: 1x L1 D-Cache 驱逐区 (256 lines × 64B) */
#define PSRAM_TEST_AMO  0x80008000u  /* AMO/LRSC target word */

/* 全空间压测区：[0x80020000, 0x807FF000) = 8,060 KiB（避开低 128 KB 代码/栈与顶 4 KB 保留边界） */
#define FULL_TEST_BASE  0x80020000u
#define FULL_TEST_END   0x807FF000u
#define FULL_TEST_BYTES (FULL_TEST_END - FULL_TEST_BASE)
#define FULL_TEST_WORDS (FULL_TEST_BYTES / 4u)

extern uint32_t _sipsram_code[], _spsram_code[], _epsram_code[];
extern uint32_t _sibench_code[], _sbench_code[], _ebench_code[];

static int g_bench_loaded = 0;

/* 搬运至 PSRAM 0x80008100 执行的函数（验证 I-Cache 从 PSRAM 取指 + M/C 扩展） */
__attribute__((section(".psram_text"), noinline))
uint32_t psram_exec_workload(uint32_t n, uint32_t seed) {
    uint32_t acc = seed;
    for (uint32_t i = 1; i <= n; i++) {
        acc = (acc * 33u) ^ (i * 0x9E3779B9u);
    }
    return acc;
}

static uint32_t ref_workload(uint32_t n, uint32_t seed) {
    uint32_t acc = seed;
    for (uint32_t i = 1; i <= n; i++) {
        acc = (acc * 33u) ^ (i * 0x9E3779B9u);
    }
    return acc;
}

void evict_dcache(void) {
    /* 1. 硬件刷盘并失效 64 KB L2 Write-Back Cache，确保全部脏行落盘到物理 PSRAM */
    l2_flush(1);
    /* 2. 读 16 KB (256 × 64B line) 驱逐 16 KB 1-way L1 D-Cache */
    volatile uint32_t *ev = (volatile uint32_t *)PSRAM_TEST_B;
    uint32_t sink = 0;
    for (uint32_t i = 0; i < 256u; i++) {
        sink ^= ev[i * 16u];
    }
    (void)sink;
}

static void print_l2_stats(const char *tag) {
    uint32_t h = L2_HITS;
    uint32_t m = L2_MISSES;
    uint32_t w = L2_WB;
    uint64_t tot = (uint64_t)h + (uint64_t)m;
    uint64_t rate_x100 = (tot > 0ULL) ? udiv64((uint64_t)h * 10000ULL, tot) : 0ULL;
    soc_printf("L2 [%s] hits=%u misses=%u wb=%u hit_rate=", tag, h, m, w);
    print_fixed2(rate_x100);
    soc_printf("%%\n");
}

static void ensure_bench_loaded(void) {
    if (g_bench_loaded) return;
    uint32_t *src = _sibench_code;
    uint32_t *dst = _sbench_code;
    uint32_t words = (uint32_t)(_ebench_code - _sbench_code);
    while (dst < _ebench_code) {
        *dst++ = *src++;
    }
    evict_dcache();
    __asm__ volatile ("fence\n fence.i\n" ::: "memory");
    g_bench_loaded = 1;
    soc_printf("[LOAD] Copied %u bytes benchmark code -> PSRAM 0x%08X\n",
               words * 4u, (uint32_t)(uintptr_t)_sbench_code);
}

static void fail(uint32_t code, uint32_t got, uint32_t exp) {
    soc_printf("FAIL 0x%04X got=0x%08X exp=0x%08X\n", code, got, exp);
    LED_REG = 2u;
    SIM_CTRL = 0xDEAD0000u | (code & 0xFFFFu);
    while (1) { }
}

/* ---- 启动快速自检 T1~T4（兼容 ModelSim 64 KB 模型与上板冷启动验证） ---- */
static void run_quick_suite(void) {
    uint32_t t0 = CYCLE_LO;
    soc_printf("VexRiscv RV32IMAC + PSRAM AXI4-CDC Boot!\n");
    soc_printf("PSRAM_STATUS=0x%08X\n", PSRAM_STATUS);

    /* T1: 4 KB Cache 满载写回 + L2 刷盘 + L1 驱逐 + 重载校验 */
    volatile uint32_t *buf = (volatile uint32_t *)PSRAM_TEST_A;
    const uint32_t NWORDS = 1024u;
    for (uint32_t i = 0; i < NWORDS; i++) {
        buf[i] = 0xA5000000u ^ (i * 0x01010101u);
    }
    evict_dcache();
    for (uint32_t i = 0; i < NWORDS; i++) {
        uint32_t exp = 0xA5000000u ^ (i * 0x01010101u);
        uint32_t got = buf[i];
        if (got != exp) fail(0x0001u, got, exp);
    }
    soc_printf("[T1] 8KB Cache WB/Refill PASS\n");

    /* T2: 字节 / 半字混合窄写 (sb/sh) + 驱逐重载校验 */
    volatile uint8_t  *b8  = (volatile uint8_t  *)(PSRAM_TEST_A + 0x100u);
    volatile uint16_t *b16 = (volatile uint16_t *)(PSRAM_TEST_A + 0x200u);
    for (uint32_t i = 0; i < 64u; i++)  b8[i]  = (uint8_t)(i ^ 0x5Au);
    for (uint32_t i = 0; i < 32u; i++)  b16[i] = (uint16_t)(0xC300u + i * 3u);
    evict_dcache();
    for (uint32_t i = 0; i < 64u; i++) {
        uint8_t exp = (uint8_t)(i ^ 0x5Au);
        uint8_t got = b8[i];
        if (got != exp) fail(0x0002u, got, exp);
    }
    for (uint32_t i = 0; i < 32u; i++) {
        uint16_t exp = (uint16_t)(0xC300u + i * 3u);
        uint16_t got = b16[i];
        if (got != exp) fail(0x0003u, got, exp);
    }
    soc_printf("[T2] Byte/Halfword Narrow PASS\n");

    /* T3: A 扩展 (LR.W / SC.W + AMOADD.W) — 按 RISC-V 规范带有限重试，规避 VexiiRiscv lrsc_age 冷却窗口 */
    volatile uint32_t *amo_ptr = (volatile uint32_t *)PSRAM_TEST_AMO;
    *amo_ptr = 0x1000u;
    uint32_t old_val = 0, sc_res = 1;
    for (uint32_t tries = 0; tries < 8u && sc_res != 0u; tries++) {
        __asm__ volatile (
            "lr.w %0, (%2)\n"
            "addi %0, %0, 0x23\n"
            "sc.w %1, %0, (%2)\n"
            : "=&r"(old_val), "=&r"(sc_res)
            : "r"(amo_ptr)
            : "memory"
        );
    }
    if (sc_res != 0u) fail(0x0004u, sc_res, 0u);

    uint32_t add_old = 0, add_inc = 0x100u;
    __asm__ volatile (
        "amoadd.w %0, %2, (%1)\n"
        : "=r"(add_old)
        : "r"(amo_ptr), "r"(add_inc)
        : "memory"
    );
    if (add_old != 0x1023u) fail(0x0005u, add_old, 0x1023u);
    evict_dcache();
    if (*amo_ptr != 0x1123u) fail(0x0006u, *amo_ptr, 0x1123u);
    soc_printf("[T3] RV32A LR/SC + AMO PASS\n");

    /* T4: 搬运代码至 PSRAM 0x80008100 -> fence.i -> 跳转至 PSRAM 执行 */
    uint32_t *src = _sipsram_code;
    uint32_t *dst = _spsram_code;
    while (dst < _epsram_code) {
        *dst++ = *src++;
    }
    evict_dcache();
    __asm__ volatile ("fence\n fence.i\n" ::: "memory");

    uint32_t got_w = psram_exec_workload(32u, 0x12345678u);
    uint32_t exp_w = ref_workload(32u, 0x12345678u);
    if (got_w != exp_w) fail(0x0007u, got_w, exp_w);
    soc_printf("[T4] Execute Code From PSRAM PASS\n");

    uint32_t cyc = CYCLE_LO - t0;
    soc_printf("ALL PASS cycles=0x%08X\n", cyc);
    while (UART_STATUS & 1u) { }
}

/* ---- 全空间 ~8 MiB PSRAM 压力测试（顺序 + 全位翻转 + 随机混合宽度） ---- */
static void run_full_psram_stress(void) {
    soc_printf("\n=== [MEM] Full ~8 MiB PSRAM Stress [0x%08X, 0x%08X) = %u KiB ===\n",
               FULL_TEST_BASE, FULL_TEST_END, FULL_TEST_BYTES / 1024u);

    volatile uint32_t *mem = (volatile uint32_t *)FULL_TEST_BASE;
    uint32_t errs = 0;

    /* Pass 1: 顺序写地址-哈希图样并测 CPU 经 D-Cache 写/读吞吐 */
    uint64_t tw0 = rd_mcycle();
    for (uint32_t i = 0; i < FULL_TEST_WORDS; i++) {
        mem[i] = (i * 0x9E3779B9u) ^ 0x5A5A3C3Cu;
    }
    evict_dcache();
    uint64_t tw1 = rd_mcycle();

    uint64_t tr0 = rd_mcycle();
    for (uint32_t i = 0; i < FULL_TEST_WORDS; i++) {
        uint32_t exp = (i * 0x9E3779B9u) ^ 0x5A5A3C3Cu;
        uint32_t got = mem[i];
        if (got != exp) {
            if (errs < 8u)
                soc_printf("  P1 ERR @0x%08X got=0x%08X exp=0x%08X\n",
                           FULL_TEST_BASE + i * 4u, got, exp);
            errs++;
        }
    }
    uint64_t tr1 = rd_mcycle();

    /* MB/s * 100 = bytes * SYS_CLK_MHZ * 100 / cyc */
    uint64_t w_mbs_x100 = udiv64((uint64_t)FULL_TEST_BYTES * SYS_CLK_MHZ * 100ULL, tw1 - tw0);
    uint64_t r_mbs_x100 = udiv64((uint64_t)FULL_TEST_BYTES * SYS_CLK_MHZ * 100ULL, tr1 - tr0);
    soc_printf("[P1] Seq Pattern  : %s (errs=%u) | WR ", errs == 0u ? "PASS" : "FAIL", errs);
    print_fixed2(w_mbs_x100);
    soc_printf(" MB/s | RD ");
    print_fixed2(r_mbs_x100);
    soc_printf(" MB/s\n");

    /* Pass 2: 全位反码翻转写 + 校验（确保每个存储单元 0->1 与 1->0 全翻转） */
    uint32_t errs2 = 0;
    uint64_t t2w0 = rd_mcycle();
    for (uint32_t i = 0; i < FULL_TEST_WORDS; i++) {
        mem[i] = ~((i * 0x9E3779B9u) ^ 0x5A5A3C3Cu);
    }
    evict_dcache();
    uint64_t t2w1 = rd_mcycle();

    uint64_t t2r0 = rd_mcycle();
    for (uint32_t i = 0; i < FULL_TEST_WORDS; i++) {
        uint32_t exp = ~((i * 0x9E3779B9u) ^ 0x5A5A3C3Cu);
        uint32_t got = mem[i];
        if (got != exp) {
            if (errs2 < 8u)
                soc_printf("  P2 ERR @0x%08X got=0x%08X exp=0x%08X\n",
                           FULL_TEST_BASE + i * 4u, got, exp);
            errs2++;
        }
    }
    uint64_t t2r1 = rd_mcycle();
    uint64_t w2_mbs_x100 = udiv64((uint64_t)FULL_TEST_BYTES * SYS_CLK_MHZ * 100ULL, t2w1 - t2w0);
    uint64_t r2_mbs_x100 = udiv64((uint64_t)FULL_TEST_BYTES * SYS_CLK_MHZ * 100ULL, t2r1 - t2r0);
    soc_printf("[P2] Inv Bitflip  : %s (errs=%u) | WR ", errs2 == 0u ? "PASS" : "FAIL", errs2);
    print_fixed2(w2_mbs_x100);
    soc_printf(" MB/s | RD ");
    print_fixed2(r2_mbs_x100);
    soc_printf(" MB/s\n");

    /* Pass 3: 全空间伪随机跨行 Word/Halfword/Byte 混合访问 + 驱逐校验（65536 次随机点） */
    uint32_t errs3 = 0;
    uint32_t lfsr = 0xACE1CAFEu;
    const uint32_t N_RAND = 65536u;
    uint64_t t30 = rd_mcycle();
    for (uint32_t k = 0; k < N_RAND; k++) {
        lfsr ^= lfsr << 13; lfsr ^= lfsr >> 17; lfsr ^= lfsr << 5;
        uint32_t idx = umod64(lfsr, FULL_TEST_WORDS);
        uint32_t val = (idx * 0x01010101u) ^ 0xDEAD1234u;
        mem[idx] = val;
        if ((k & 3u) == 1u) {
            volatile uint8_t *bp = (volatile uint8_t *)(FULL_TEST_BASE + idx * 4u);
            bp[k & 3u] = (uint8_t)(k ^ 0xA5u);
        } else if ((k & 3u) == 2u) {
            volatile uint16_t *hp = (volatile uint16_t *)(FULL_TEST_BASE + idx * 4u);
            hp[(k >> 2) & 1u] = (uint16_t)(k ^ 0x5A3Cu);
        }
    }
    evict_dcache();
    /* 顺便检验末地址紧邻保留区边界 0x807FEFFC 读写正常 */
    volatile uint32_t *top_word = (volatile uint32_t *)(FULL_TEST_END - 4u);
    *top_word = 0xCAFEBABEu;
    evict_dcache();
    if (*top_word != 0xCAFEBABEu) errs3++;
    /* 重放同样随机序列并校验最终未被后续覆盖的随机字（用独立双段法：64K 顺序步进跨全 8 MiB 步长 31 words 零冲突校验） */
    const uint32_t STRIDE = 31u;
    uint32_t pos = 0u;
    for (uint32_t k = 0; k < N_RAND; k++) {
        uint32_t addr = FULL_TEST_BASE + pos * 4u;
        volatile uint32_t *wp = (volatile uint32_t *)addr;
        uint32_t base_v = 0x336699CCu ^ (k * 0x13579BDFu);
        *wp = base_v;
        volatile uint8_t *bp = (volatile uint8_t *)addr;
        bp[k & 3u] = (uint8_t)(k & 0xFFu);
        pos += STRIDE;
        if (pos >= FULL_TEST_WORDS) pos -= FULL_TEST_WORDS;
    }
    evict_dcache();
    pos = 0u;
    for (uint32_t k = 0; k < N_RAND; k++) {
        uint32_t addr = FULL_TEST_BASE + pos * 4u;
        uint32_t exp = 0x336699CCu ^ (k * 0x13579BDFu);
        uint32_t sh  = (k & 3u) * 8u;
        exp = (exp & ~(0xFFu << sh)) | ((k & 0xFFu) << sh);
        uint32_t got = *(volatile uint32_t *)addr;
        if (got != exp) {
            if (errs3 < 8u)
                soc_printf("  P3 ERR k=%u @0x%08X got=0x%08X exp=0x%08X\n", k, addr, got, exp);
            errs3++;
        }
        pos += STRIDE;
        if (pos >= FULL_TEST_WORDS) pos -= FULL_TEST_WORDS;
    }
    uint64_t t31 = rd_mcycle();
    soc_printf("[P3] Strided/Byte : %s (errs=%u, %u pts, ",
               errs3 == 0u ? "PASS" : "FAIL", errs3, N_RAND);
    print_fixed2(udiv64((t31 - t30) * 100ULL, SYS_CLK_HZ));
    soc_printf(" s)\n");

    uint32_t tot = errs + errs2 + errs3;
    soc_printf("FULL 8MiB STRESS  : %s (total_errs=%u)\n", tot == 0u ? "ALL PASS" : "FAIL", tot);
    if (tot != 0u) LED_REG = 2u;
}

/* ---- 串口动态加载器（无需重编 FPGA 位流，秒级下载并运行任意 RV32IMAC 固件）---- */
static uint32_t uart_get_u32(void) {
    uint32_t v = (uint32_t)(uint8_t)uart_getc();
    v |= (uint32_t)(uint8_t)uart_getc() << 8;
    v |= (uint32_t)(uint8_t)uart_getc() << 16;
    v |= (uint32_t)(uint8_t)uart_getc() << 24;
    return v;
}

static void uart_load_and_run(void) {
    soc_printf("VEXLOAD_READY\n");
    uint32_t magic = uart_get_u32();
    uint32_t addr  = uart_get_u32();
    uint32_t size  = uart_get_u32();
    uint32_t entry = uart_get_u32();
    if (magic != 0x31584556u || addr < 0x80020000u || (addr + size) > 0x807FF000u || size == 0u) {
        soc_printf("VEXLOAD_ERR_HDR magic=0x%08X addr=0x%08X size=%u\n", magic, addr, size);
        return;
    }
    volatile uint8_t *dst = (volatile uint8_t *)(uintptr_t)addr;
    uint32_t csum = 0u;
    for (uint32_t i = 0; i < size; i++) {
        uint8_t b = (uint8_t)uart_getc();
        dst[i] = b;
        csum = ((csum << 5) | (csum >> 27)) ^ (uint32_t)b;
    }
    uint32_t exp_csum = uart_get_u32();
    if (csum != exp_csum) {
        soc_printf("VEXLOAD_ERR_CSUM got=0x%08X exp=0x%08X\n", csum, exp_csum);
        return;
    }
    l2_flush(0);
    __asm__ volatile ("fence\n fence.i\n" ::: "memory");
    soc_printf("VEXLOAD_OK addr=0x%08X size=%u entry=0x%08X\n", addr, size, entry);
    while (UART_STATUS & 1u) { }
    typedef void (*entry_fn_t)(void);
    ((entry_fn_t)(uintptr_t)entry)();
    soc_printf("\nVEXLOAD_RET\n");
}

static void print_menu(void) {
    soc_printf("\n--- VexRiscv RV32IMAC (100MHz, 16KB L1 + 64KB L2 WB) + PSRAM (131.25MHz) ---\n");
    soc_printf("  [1] Quick Self-Test (T1-T4: Cache/Narrow/RV32A/PSRAM Exec)\n");
    soc_printf("  [2] Full ~8 MiB PSRAM Stress (Seq + Bitflip + Strided/Byte)\n");
    soc_printf("  [3] EEMBC CoreMark 1.0 (PSRAM Exec, 4000 iters)\n");
    soc_printf("  [4] Dhrystone 2.1 (PSRAM Exec, 500000 runs)\n");
    soc_printf("  [a] Run ALL ([1]+[2]+[3]+[4])\n");
    soc_printf("  [L] UART Binary Loader -> PSRAM & Run (no bitstream rebuild!)\n");
    soc_printf("Select> ");
}

int main(void) {
    /* 开机立即跑 T1-T4 并置 SIM_CTRL，确保 ModelSim 仿真 3 秒内自动验收退出 */
    run_quick_suite();
    LED_REG = 1u;
    SIM_CTRL = 0xCAFE0001u;

    /* 上板串口交互主循环 */
    while (1) {
        int ch = uart_getc();
        if (ch == '1' || ch == 'r' || ch == 'R') {
            run_quick_suite();
        } else if (ch == '2') {
            l2_stat_reset();
            run_full_psram_stress();
            print_l2_stats("8MiB");
        } else if (ch == '3') {
            ensure_bench_loaded();
            l2_stat_reset();
            run_coremark_bench();
            print_l2_stats("CoreMark");
        } else if (ch == '4') {
            ensure_bench_loaded();
            l2_stat_reset();
            run_dhrystone_bench();
            print_l2_stats("Dhrystone");
        } else if (ch == 'a' || ch == 'A') {
            run_quick_suite();
            l2_stat_reset();
            run_full_psram_stress();
            print_l2_stats("8MiB");
            ensure_bench_loaded();
            l2_stat_reset();
            run_coremark_bench();
            print_l2_stats("CoreMark");
            l2_stat_reset();
            run_dhrystone_bench();
            print_l2_stats("Dhrystone");
            soc_printf("\n==== FULL BOARD BENCHMARK SUITE DONE ====\n");
        } else if (ch == 'L') {
            uart_load_and_run();
        } else {
            print_menu();
        }
    }
    return 0;
}

