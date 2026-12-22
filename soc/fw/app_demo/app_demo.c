/* 独立可加载示例固件：编译到 PSRAM 0x80020000，通过 uart_load.py 动态下载运行（无需重编 FPGA 位流） */
#include <stdint.h>

#define UART_TXDATA (*(volatile uint32_t *)0xF0000000u)
#define UART_STATUS (*(volatile uint32_t *)0xF0000004u)
#define CYCLE_LO    (*(volatile uint32_t *)0xF0000014u)

static void putc_mmio(char c) {
    while (UART_STATUS & 1u) { }
    UART_TXDATA = (uint32_t)(uint8_t)c;
}

static void puts_mmio(const char *s) {
    while (*s) putc_mmio(*s++);
}

static void puthex_mmio(uint32_t v) {
    static const char hex[] = "0123456789ABCDEF";
    for (int i = 28; i >= 0; i -= 4) putc_mmio(hex[(v >> i) & 0xFu]);
}

__attribute__((section(".text.entry")))
void app_entry(void) {
    uint32_t t0 = CYCLE_LO;
    uint32_t acc = 0x12345678u;
    for (uint32_t i = 1; i <= 10000u; i++) {
        acc = (acc * 33u) ^ (i * 0x9E3779B9u);
    }
    uint32_t dt = CYCLE_LO - t0;
    puts_mmio("[APP_DEMO] Loaded dynamically into PSRAM @ 0x80020000!\n");
    puts_mmio("[APP_DEMO] hash=0x");
    puthex_mmio(acc);
    puts_mmio(" cycles=0x");
    puthex_mmio(dt);
    puts_mmio("\n");
}
