/* VexRiscv RV32IMAC + 8 MiB PSRAM 裸机应用编程模板 */
#include "vex_soc_hal.h"

static uint32_t g_buf[256];

int app_main(void) {
    uint64_t t0 = soc_mcycle();
    uint32_t acc = 0x20261223u;
    for (uint32_t i = 0; i < 256u; i++) {
        acc = (acc * 33u) ^ (i * 0x9E3779B9u);
        g_buf[i] = acc;
    }
    uint32_t chk = 0;
    for (uint32_t i = 0; i < 256u; i++) {
        chk ^= g_buf[i];
    }
    uint64_t dt = soc_mcycle() - t0;

    soc_uart_puts("[TEMPLATE] Hello from PSRAM @ 0x80020000!\n");
    soc_uart_puts("[TEMPLATE] chk=0x");
    soc_uart_puthex(chk);
    soc_uart_puts(" cycles=0x");
    soc_uart_puthex((uint32_t)dt);
    soc_uart_puts(" l2_hits=0x");
    soc_uart_puthex(L2_HITS);
    soc_uart_puts("\n");
    return 0;
}
