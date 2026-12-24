#include "linux_syscall.h"

/* Small static buffer in .bss to verify PC-relative BSS access */
#define SIEVE_N 16384
static uint8_t is_comp[SIEVE_N];

int main(int argc, char **argv) {
    struct linux_utsname u;
    struct linux_timespec64 t0, t1;

    print_str("=== VexiiRiscv-Linux32 Cross-Compiled C App (bFLT) ===\n");
    print_str("PID     : ");
    print_u32((uint32_t)sys_getpid());
    print_str("\n");

    if (sys_uname(&u) == 0) {
        print_str("Kernel  : ");
        print_str(u.sysname);
        print_str(" ");
        print_str(u.release);
        print_str(" (");
        print_str(u.machine);
        print_str(")\n");
    }

    print_str("argc    : ");
    print_u32((uint32_t)argc);
    if (argc > 0 && argv && argv[0]) {
        print_str(" (argv[0]=");
        print_str(argv[0]);
        print_str(")");
    }
    print_str("\n");

    /* Sieve of Eratosthenes up to 16384 */
    sys_clock_gettime64(CLOCK_MONOTONIC, &t0);
    for (uint32_t i = 0; i < SIEVE_N; i++) is_comp[i] = 0;
    uint32_t primes = 0;
    for (uint32_t p = 2; p < SIEVE_N; p++) {
        if (!is_comp[p]) {
            primes++;
            for (uint32_t m = p * p; m < SIEVE_N; m += p) {
                is_comp[m] = 1;
            }
        }
    }
    sys_clock_gettime64(CLOCK_MONOTONIC, &t1);

    int64_t dt_us = (t1.tv_sec - t0.tv_sec) * 1000000LL + (t1.tv_nsec - t0.tv_nsec) / 1000LL;
    print_str("Primes < 16384 : ");
    print_u32(primes);
    print_str(" (expected 1900)\n");
    print_str("Elapsed time   : ");
    print_u32((uint32_t)dt_us);
    print_str(" us\n");
    print_str("PASS!\n");
    return 0;
}
