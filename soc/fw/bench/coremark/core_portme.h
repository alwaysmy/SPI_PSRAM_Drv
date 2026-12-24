#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#include "soc_hw.h"

#define HAS_FLOAT           0
#define HAS_TIME_H          0
#define USE_CLOCK           0
#define HAS_STDIO           0
#define HAS_PRINTF          0

#ifndef COMPILER_VERSION
#define COMPILER_VERSION    "riscv-wch-elf-gcc " __VERSION__
#endif
#ifndef COMPILER_FLAGS
#define COMPILER_FLAGS      "-march=rv32imac -O3 -funroll-loops"
#endif
#ifndef MEM_LOCATION
#define MEM_LOCATION        "PSRAM_STACK"
#endif

typedef signed short        ee_s16;
typedef unsigned short      ee_u16;
typedef signed int          ee_s32;
typedef double              ee_f32;
typedef unsigned char       ee_u8;
typedef unsigned int        ee_u32;
typedef unsigned long long  ee_u64;
typedef ee_u32              ee_ptr_int;
typedef unsigned int        ee_size_t;

#ifndef NULL
#define NULL                ((void *)0)
#endif

#define align_mem(x)        (void *)(4 + (((ee_ptr_int)(x) - 1) & ~3))

#define CORETIMETYPE        ee_u64
typedef ee_u64              CORE_TICKS;

#define SEED_METHOD         SEED_VOLATILE
#define MEM_METHOD          MEM_STACK
#define MULTITHREAD         1
#define USE_PTHREAD         0
#define USE_FORK            0
#define USE_SOCKET          0

#define MAIN_HAS_NOARGC     1
#define MAIN_HAS_NORETURN   0
#define MAIN_RETURN_VAL     0
#define MAIN_RETURN_TYPE    int

typedef ee_u32              core_portable;

#ifndef ITERATIONS
#define ITERATIONS          6000
#endif

extern ee_u32 default_num_contexts;

void        portable_init(core_portable *p, int *argc, char *argv[]);
void        portable_fini(core_portable *p);
int         ee_printf(const char *fmt, ...);

#define ee_printf           soc_printf

#endif
