#include <stdint.h>

extern void s_trap_entry(void);

/* Sv32 2-level page tables (4 KiB aligned) */
static uint32_t root_pt[1024] __attribute__((aligned(4096)));
static uint32_t leaf_pt[1024] __attribute__((aligned(4096)));

static volatile uint32_t g_fault_count = 0;
static volatile uint32_t g_fault_cause = 0;
static volatile uint32_t g_fault_tval  = 0;
static volatile uint32_t g_timer_irqs  = 0;

struct sbiret {
    long error;
    long value;
};

static inline struct sbiret sbi_ecall(uint32_t eid, uint32_t fid,
                                      uint32_t a0, uint32_t a1, uint32_t a2) {
    register uint32_t r0 __asm__("a0") = a0;
    register uint32_t r1 __asm__("a1") = a1;
    register uint32_t r2 __asm__("a2") = a2;
    register uint32_t r6 __asm__("a6") = fid;
    register uint32_t r7 __asm__("a7") = eid;
    __asm__ volatile("ecall"
                     : "+r"(r0), "+r"(r1)
                     : "r"(r2), "r"(r6), "r"(r7)
                     : "memory");
    struct sbiret ret = { (long)r0, (long)r1 };
    return ret;
}

static void sbi_putc(char c) {
    struct sbiret r = sbi_ecall(0x4442434E, 2, (uint8_t)c, 0, 0);
    if (r.error != 0) {
        sbi_ecall(1, 0, (uint8_t)c, 0, 0);
    }
}

static void puts_sbi(const char *s) {
    while (*s) {
        if (*s == '\n') sbi_putc('\r');
        sbi_putc(*s++);
    }
}

static void put_hex32(uint32_t v) {
    static const char hex[] = "0123456789abcdef";
    puts_sbi("0x");
    for (int i = 7; i >= 0; i--) {
        sbi_putc(hex[(v >> (i * 4)) & 0xF]);
    }
}

static void put_u32(uint32_t v) {
    char buf[12];
    int i = 0;
    if (v == 0) { sbi_putc('0'); return; }
    while (v) { buf[i++] = (char)('0' + (v % 10)); v /= 10; }
    while (i--) sbi_putc(buf[i]);
}

static inline uint64_t rdtime64(void) {
    uint32_t hi1, lo, hi2;
    do {
        __asm__ volatile("rdtimeh %0" : "=r"(hi1));
        __asm__ volatile("rdtime  %0" : "=r"(lo));
        __asm__ volatile("rdtimeh %0" : "=r"(hi2));
    } while (hi1 != hi2);
    return ((uint64_t)hi1 << 32) | lo;
}

static void sbi_set_timer(uint64_t stime) {
    sbi_ecall(0x54494D45, 0, (uint32_t)stime, (uint32_t)(stime >> 32), 0);
}

uint32_t s_trap_handler(uint32_t scause, uint32_t sepc, uint32_t stval) {
    if (scause == 0x80000005u) {
        g_timer_irqs++;
        sbi_set_timer(0xFFFFFFFFFFFFFFFFULL);
        return sepc;
    }
    if (scause == 15u || scause == 13u) {
        g_fault_count++;
        g_fault_cause = scause;
        g_fault_tval  = stval;
        uint16_t inst = *(volatile uint16_t *)sepc;
        return sepc + (((inst & 3u) == 3u) ? 4u : 2u);
    }
    puts_sbi("[S-TRAP] UNEXPECTED scause=");
    put_hex32(scause);
    puts_sbi(" sepc=");
    put_hex32(sepc);
    puts_sbi(" stval=");
    put_hex32(stval);
    puts_sbi("\n");
    for (;;) { __asm__ volatile("wfi"); }
}

#define PTE_V (1u << 0)
#define PTE_R (1u << 1)
#define PTE_W (1u << 2)
#define PTE_X (1u << 3)
#define PTE_A (1u << 6)
#define PTE_D (1u << 7)

static inline uint32_t make_pte(uint32_t pa, uint32_t flags) {
    return ((pa >> 12) << 10) | flags;
}

void sv32_main(uint32_t hartid, uint32_t dtb_pa) {
    puts_sbi("\n======================================================\n");
    puts_sbi("  OpenSBI -> S-mode Sv32 MMU Hardware Verification\n");
    puts_sbi("======================================================\n");
    puts_sbi("hartid = "); put_u32(hartid);
    puts_sbi(", dtb = "); put_hex32(dtb_pa); puts_sbi("\n");

    struct sbiret spec  = sbi_ecall(0x10, 0, 0, 0, 0);
    struct sbiret impl  = sbi_ecall(0x10, 1, 0, 0, 0);
    struct sbiret march = sbi_ecall(0x10, 5, 0, 0, 0);
    puts_sbi("SBI Spec="); put_hex32((uint32_t)spec.value);
    puts_sbi(" ImplID="); put_u32((uint32_t)impl.value);
    puts_sbi(" marchid="); put_hex32((uint32_t)march.value);
    puts_sbi("\n");

    __asm__ volatile("csrw stvec, %0" :: "r"((uint32_t)s_trap_entry));

    root_pt[0x200] = make_pte(0x80000000u, PTE_V | PTE_R | PTE_W | PTE_X | PTE_A | PTE_D);
    root_pt[0x201] = make_pte(0x80400000u, PTE_V | PTE_R | PTE_W | PTE_X | PTE_A | PTE_D);
    root_pt[0x040] = make_pte(0x10000000u, PTE_V | PTE_R | PTE_W | PTE_A | PTE_D);
    root_pt[0x300] = make_pte((uint32_t)leaf_pt, PTE_V);

    leaf_pt[1] = make_pte(0x80200000u, PTE_V | PTE_R | PTE_W | PTE_A | PTE_D);
    leaf_pt[2] = make_pte(0x80200000u, PTE_V | PTE_R | PTE_W | PTE_A | PTE_D);
    leaf_pt[3] = make_pte(0x80200000u, PTE_V | PTE_R | PTE_A | PTE_D);

    *(volatile uint32_t *)0x80200000u = 0x11223344u;
    *(volatile uint32_t *)0x80201000u = 0xDEADBEEFu;

    uint32_t satp_val = (1u << 31) | (((uint32_t)root_pt) >> 12);
    __asm__ volatile("csrw satp, %0\nsfence.vma zero, zero" :: "r"(satp_val) : "memory");
    uint32_t satp_rb = 0;
    __asm__ volatile("csrr %0, satp" : "=r"(satp_rb));
    puts_sbi("[T0] satp enabled = "); put_hex32(satp_rb);
    if ((satp_rb >> 31) == 1u) puts_sbi(" (Sv32 ACTIVE) -> PASS\n");
    else { puts_sbi(" -> FAIL\n"); return; }

    volatile uint32_t *va1 = (volatile uint32_t *)0xC0001000u;
    volatile uint32_t *va2 = (volatile uint32_t *)0xC0002000u;
    volatile uint32_t *pa0 = (volatile uint32_t *)0x80200000u;
    *va1 = 0xCAFEBABEu;
    uint32_t r_va2 = *va2;
    uint32_t r_pa0 = *pa0;
    puts_sbi("[T1] Sv32 4KB VA->PA & alias: va2="); put_hex32(r_va2);
    puts_sbi(" pa="); put_hex32(r_pa0);
    if (r_va2 == 0xCAFEBABEu && r_pa0 == 0xCAFEBABEu) puts_sbi(" -> PASS\n");
    else { puts_sbi(" -> FAIL\n"); return; }

    leaf_pt[1] = make_pte(0x80201000u, PTE_V | PTE_R | PTE_W | PTE_A | PTE_D);
    __asm__ volatile("sfence.vma zero, zero" ::: "memory");
    uint32_t r_remap = *va1;
    puts_sbi("[T2] sfence.vma TLB shootdown: va1="); put_hex32(r_remap);
    if (r_remap == 0xDEADBEEFu) puts_sbi(" -> PASS\n");
    else { puts_sbi(" -> FAIL\n"); return; }

    volatile uint32_t *va_ro = (volatile uint32_t *)0xC0003000u;
    *va_ro = 0xBAD00000u;
    puts_sbi("[T3] Sv32 RO Store Page Fault: count="); put_u32(g_fault_count);
    puts_sbi(" scause="); put_u32(g_fault_cause);
    puts_sbi(" stval="); put_hex32(g_fault_tval);
    if (g_fault_count == 1u && g_fault_cause == 15u && g_fault_tval == 0xC0003000u)
        puts_sbi(" -> PASS\n");
    else { puts_sbi(" -> FAIL\n"); return; }

    uint64_t t_now = rdtime64();
    sbi_set_timer(t_now + 50000ULL);
    __asm__ volatile("csrs sie, %0" :: "r"(1u << 5));
    __asm__ volatile("csrs sstatus, %0" :: "r"(1u << 1));
    uint64_t t_deadline = t_now + 500000ULL;
    while (g_timer_irqs == 0 && rdtime64() < t_deadline) {
        __asm__ volatile("nop");
    }
    uint64_t t_end = rdtime64();
    puts_sbi("[T4] OpenSBI STIP S-mode Timer IRQ: count="); put_u32(g_timer_irqs);
    puts_sbi(" dt_ticks="); put_u32((uint32_t)(t_end - t_now));
    if (g_timer_irqs >= 1u) puts_sbi(" -> PASS\n");
    else { puts_sbi(" -> FAIL\n"); return; }

    puts_sbi("\n>>> ALL 4 OPENSBI + SV32 MMU HARDWARE TESTS PASSED! <<<\n");

    /* Write verification mailbox at PA 0x80202000 (identity-mapped) for JTAG readback */
    volatile uint32_t *mb = (volatile uint32_t *)0x80202000u;
    mb[1] = 0x1Fu;
    mb[2] = satp_rb;
    mb[3] = g_fault_cause;
    mb[4] = g_timer_irqs;
    mb[5] = (uint32_t)march.value;
    mb[0] = 0x53563332u; /* "SV32" */
}
