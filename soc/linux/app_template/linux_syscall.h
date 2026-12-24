#ifndef LINUX_SYSCALL_H
#define LINUX_SYSCALL_H

#include <stdint.h>
#include <stddef.h>

/* Linux RISC-V generic syscall numbers (asm-generic/unistd.h) */
#define SYS_read           63
#define SYS_write          64
#define SYS_exit           93
#define SYS_exit_group     94
#define SYS_uname         160
#define SYS_getpid        172
#define SYS_clock_gettime 403  /* RV32 64-bit time_t clock_gettime64 */
#define CLOCK_MONOTONIC     1

struct linux_timespec64 {
    int64_t tv_sec;
    int64_t tv_nsec;
};

struct linux_utsname {
    char sysname[65];
    char nodename[65];
    char release[65];
    char version[65];
    char machine[65];
    char domainname[65];
};

static inline long syscall1(long nr, long a0) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a7 __asm__("a7") = nr;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a7) : "memory");
    return r_a0;
}

static inline long syscall2(long nr, long a0, long a1) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a1 __asm__("a1") = a1;
    register long r_a7 __asm__("a7") = nr;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a1), "r"(r_a7) : "memory");
    return r_a0;
}

static inline long syscall3(long nr, long a0, long a1, long a2) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a1 __asm__("a1") = a1;
    register long r_a2 __asm__("a2") = a2;
    register long r_a7 __asm__("a7") = nr;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a1), "r"(r_a2), "r"(r_a7) : "memory");
    return r_a0;
}

static inline long sys_write(int fd, const void *buf, size_t len) {
    return syscall3(SYS_write, fd, (long)buf, (long)len);
}

static inline void sys_exit(int code) {
    syscall1(SYS_exit_group, code);
    for (;;) {}
}

static inline long sys_getpid(void) {
    return syscall1(SYS_getpid, 0);
}

static inline long sys_uname(struct linux_utsname *u) {
    return syscall1(SYS_uname, (long)u);
}

static inline long sys_clock_gettime64(int clk_id, struct linux_timespec64 *ts) {
    return syscall2(SYS_clock_gettime, clk_id, (long)ts);
}

static inline size_t my_strlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

static inline void print_str(const char *s) {
    sys_write(1, s, my_strlen(s));
}

static inline void print_u32(uint32_t v) {
    char buf[12];
    int i = 0;
    if (v == 0) {
        sys_write(1, "0", 1);
        return;
    }
    while (v > 0) {
        buf[i++] = (char)('0' + (v % 10));
        v /= 10;
    }
    while (i > 0) {
        i--;
        sys_write(1, &buf[i], 1);
    }
}

static inline void print_hex32(uint32_t v) {
    const char hex[] = "0123456789abcdef";
    char buf[10];
    buf[0] = '0';
    buf[1] = 'x';
    for (int i = 0; i < 8; i++) {
        buf[2 + i] = hex[(v >> (28 - 4 * i)) & 0xF];
    }
    sys_write(1, buf, 10);
}

#endif /* LINUX_SYSCALL_H */
