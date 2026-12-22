#include "coremark.h"

/* Official EEMBC CoreMark Performance Run seeds (0, 0, 0x66) */
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

ee_u32 default_num_contexts = 1;

static uint64_t cm_start_cyc = 0;
static uint64_t cm_stop_cyc  = 0;
static uint64_t cm_start_ins = 0;
static uint64_t cm_stop_ins  = 0;

#define EE_TICKS_PER_SEC SYS_CLK_HZ

void start_time(void) {
    cm_start_ins = rd_minstret();
    cm_start_cyc = rd_mcycle();
}

void stop_time(void) {
    cm_stop_cyc = rd_mcycle();
    cm_stop_ins = rd_minstret();
}

CORE_TICKS get_time(void) {
    return (CORE_TICKS)(cm_stop_cyc - cm_start_cyc);
}

secs_ret time_in_secs(CORE_TICKS ticks) {
    return (secs_ret)udiv64((uint64_t)ticks, EE_TICKS_PER_SEC);
}

void portable_init(core_portable *p, int *argc, char *argv[]) {
    (void)argc;
    (void)argv;
    *p = 1;
}

void portable_fini(core_portable *p) {
    *p = 0;
}

extern int coremark_main(void);

void run_coremark_bench(void) {
    soc_printf("\n=== [BENCH] EEMBC CoreMark 1.0 (Code+Data in PSRAM @ %u MHz) ===\n",
               (uint32_t)SYS_CLK_MHZ);
    seed1_volatile = 0x0;
    seed2_volatile = 0x0;
    seed3_volatile = 0x66;
    seed4_volatile = ITERATIONS;
    seed5_volatile = 0;

    coremark_main();

    uint64_t cyc = cm_stop_cyc - cm_start_cyc;
    uint64_t ins = cm_stop_ins - cm_start_ins;
    uint64_t iter = (uint64_t)ITERATIONS;
    /* secs_x100 = cyc * 100 / SYS_CLK_HZ */
    uint64_t secs_x100 = udiv64(cyc * 100ULL, SYS_CLK_HZ);
    /* CoreMark/s * 100 = iter * SYS_CLK_HZ * 100 / cyc */
    uint64_t cm_x100 = udiv64(iter * SYS_CLK_HZ * 100ULL, cyc);
    /* CoreMark/MHz * 100 = cm_x100 / SYS_CLK_MHZ */
    uint64_t cm_mhz_x100 = udiv64(cm_x100, SYS_CLK_MHZ);
    /* IPC * 100 = ins * 100 / cyc */
    uint64_t ipc_x100 = udiv64(ins * 100ULL, cyc);

    soc_printf("CoreMark Exact   : "); print_fixed2(cm_x100);
    soc_printf(" CoreMark ("); print_fixed2(cm_mhz_x100);
    soc_printf(" CoreMark/MHz)\n");
    soc_printf("Elapsed          : "); print_fixed2(secs_x100);
    soc_printf(" s | cycles=%llu | instret=%llu | IPC=",
               (unsigned long long)cyc, (unsigned long long)ins);
    print_fixed2(ipc_x100);
    soc_printf("\n");
}
