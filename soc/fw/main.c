#include <stdint.h>

#define MMIO_BASE       0xF0000000u
#define UART_TXDATA     (*(volatile uint32_t *)(MMIO_BASE + 0x00u))
#define UART_STATUS     (*(volatile uint32_t *)(MMIO_BASE + 0x04u))
#define UART_RXDATA     (*(volatile uint32_t *)(MMIO_BASE + 0x08u))
#define PSRAM_STATUS    (*(volatile uint32_t *)(MMIO_BASE + 0x10u))
#define CYCLE_LO        (*(volatile uint32_t *)(MMIO_BASE + 0x14u))
#define LED_REG         (*(volatile uint32_t *)(MMIO_BASE + 0x20u))
#define SIM_CTRL        (*(volatile uint32_t *)(MMIO_BASE + 0xF0u))

#define PSRAM_TEST_A    0x80002000u  /* 8 KB: 2x D-Cache size */
#define PSRAM_TEST_B    0x80004000u  /* 8 KB: eviction region */
#define PSRAM_TEST_AMO  0x80006000u

extern uint32_t _sipsram_code[], _spsram_code[], _epsram_code[];

static void uart_putc(char c) {
    while (UART_STATUS & 1u) { }
    UART_TXDATA = (uint32_t)(uint8_t)c;
}

static void uart_puts(const char *s) {
    while (*s) {
        uart_putc(*s++);
    }
}

static void uart_puthex(uint32_t v) {
    static const char hex[] = "0123456789ABCDEF";
    for (int i = 28; i >= 0; i -= 4) {
        uart_putc(hex[(v >> i) & 0xFu]);
    }
}

/* 搬运至 PSRAM 0x80008000 执行的函数（验证 I-Cache 从 PSRAM 取指 + M/C 扩展） */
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

static void evict_dcache(void) {
    volatile uint32_t *ev = (volatile uint32_t *)PSRAM_TEST_B;
    uint32_t sink = 0;
    /* 64B line, 4KB cache = 64 lines -> 读取 128 个 line (8KB) 彻底驱逐脏行 */
    for (uint32_t i = 0; i < 128u; i++) {
        sink ^= ev[i * 16u];
    }
    (void)sink;
}

static void fail(uint32_t code, uint32_t got, uint32_t exp) {
    uart_puts("FAIL ");
    uart_puthex(code);
    uart_puts(" got=");
    uart_puthex(got);
    uart_puts(" exp=");
    uart_puthex(exp);
    uart_puts("\n");
    LED_REG = 2u;
    SIM_CTRL = 0xDEAD0000u | (code & 0xFFFFu);
    while (1) { }
}

static void run_suite(void) {
    uint32_t t0 = CYCLE_LO;
    uart_puts("VexRiscv RV32IMAC + PSRAM AXI4-CDC Boot!\n");
    uart_puts("PSRAM_STATUS=0x");
    uart_puthex(PSRAM_STATUS);
    uart_puts("\n");

    /* ---- T1: 8 KB Cache 满载写回 + 驱逐 + 重载校验 ---- */
    volatile uint32_t *buf = (volatile uint32_t *)PSRAM_TEST_A;
    const uint32_t NWORDS = 2048u; /* 8 KB = 2x D-Cache */
    for (uint32_t i = 0; i < NWORDS; i++) {
        buf[i] = 0xA5000000u ^ (i * 0x01010101u);
    }
    evict_dcache();
    for (uint32_t i = 0; i < NWORDS; i++) {
        uint32_t exp = 0xA5000000u ^ (i * 0x01010101u);
        uint32_t got = buf[i];
        if (got != exp) fail(0x0001u, got, exp);
    }
    uart_puts("[T1] 8KB Cache WB/Refill PASS\n");

    /* ---- T2: 字节 / 半字混合窄写 (sb/sh) + 驱逐重载校验 ---- */
    volatile uint8_t  *b8  = (volatile uint8_t  *)(PSRAM_TEST_A + 0x100u);
    volatile uint16_t *b16 = (volatile uint16_t *)(PSRAM_TEST_A + 0x200u);
    for (uint32_t i = 0; i < 64u; i++) {
        b8[i] = (uint8_t)(i ^ 0x5Au);
    }
    for (uint32_t i = 0; i < 32u; i++) {
        b16[i] = (uint16_t)(0xC300u + i * 3u);
    }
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
    uart_puts("[T2] Byte/Halfword Narrow PASS\n");

    /* ---- T3: A 扩展 (LR.W / SC.W + AMOADD.W) ---- */
    volatile uint32_t *amo_ptr = (volatile uint32_t *)PSRAM_TEST_AMO;
    *amo_ptr = 0x1000u;
    uint32_t old_val = 0, sc_res = 1;
    __asm__ volatile (
        "lr.w %0, (%2)\n"
        "addi %0, %0, 0x23\n"
        "sc.w %1, %0, (%2)\n"
        : "=&r"(old_val), "=&r"(sc_res)
        : "r"(amo_ptr)
        : "memory"
    );
    if (sc_res != 0u) fail(0x0004u, sc_res, 0u);

    uint32_t add_old = 0;
    uint32_t add_inc = 0x100u;
    __asm__ volatile (
        "amoadd.w %0, %2, (%1)\n"
        : "=r"(add_old)
        : "r"(amo_ptr), "r"(add_inc)
        : "memory"
    );
    if (add_old != 0x1023u) fail(0x0005u, add_old, 0x1023u);

    evict_dcache();
    if (*amo_ptr != 0x1123u) fail(0x0006u, *amo_ptr, 0x1123u);
    uart_puts("[T3] RV32A LR/SC + AMO PASS\n");

    /* ---- T4: 搬运代码至 PSRAM 0x80008000 -> fence.i -> 跳转至 PSRAM 执行 ---- */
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
    uart_puts("[T4] Execute Code From PSRAM PASS\n");

    uint32_t cyc = CYCLE_LO - t0;
    uart_puts("ALL PASS cycles=0x");
    uart_puthex(cyc);
    uart_puts("\n");

    while (UART_STATUS & 1u) { }
}

int main(void) {
    run_suite();
    LED_REG = 1u;
    SIM_CTRL = 0xCAFE0001u;

    /* 上板交互：打开串口后按任意键可重复触发全套测试并打印结果 */
    while (1) {
        if (UART_STATUS & 2u) {
            (void)UART_RXDATA;
            run_suite();
        }
    }
    return 0;
}
