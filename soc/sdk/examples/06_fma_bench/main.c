/*=============================================================================================
 * 06_fma_bench : VexiiRiscv RV32IMAFC 单精度真 IEEE-754 FMA 精度与算力专项基准
 * 覆盖：
 *   1. 单舍入真 FMA 精度校验：fmadd.s(a, b, c) 精确抵消（单独 mul+add 会完全丢失低位精度）
 *   2. 4×4 浮点矩阵乘法（MatMul4x4，2000 次，统计单次耗时与 MFLOP/s）
 *   3. 256 点单精度向量点积 DotProduct（1000 次，4 路累加展开释放 FMA 流水线）
 *   4. 32 阶单精度浮点 FIR 滤波器（256 采样点 × 20 次）
 *=============================================================================================*/
#include "vex_soc_hal.h"
#include "vex_soc_fmt.h"

static inline float hw_fmadd_s(float a, float b, float c) {
    float r;
    __asm__ ("fmadd.s %0, %1, %2, %3" : "=f"(r) : "f"(a), "f"(b), "f"(c));
    return r;
}

static inline float hw_mul_then_add(float a, float b, float c) {
    float p, r;
    __asm__ ("fmul.s %0, %1, %2" : "=f"(p) : "f"(a), "f"(b));
    __asm__ ("fadd.s %0, %1, %2" : "=f"(r) : "f"(p), "f"(c));
    return r;
}

static int test_fma_single_rounding(void) {
    /* a = 1 + 2^-12, b = 1 + 2^-12 => 精确积 = 1 + 2^-11 + 2^-24
     * c = -(1 + 2^-11)
     * 单独 fmul.s 会把 2^-24 舍入掉，再加 c 得到 0.0f；
     * 真单舍入 fmadd.s 保留完整 48-bit 乘积后再加 c，精确得到 2^-24 (0x33800000)！ */
    volatile float a = 1.0f + (1.0f / 4096.0f);
    volatile float b = 1.0f + (1.0f / 4096.0f);
    volatile float c = -(1.0f + (1.0f / 2048.0f));

    float r_fma = hw_fmadd_s(a, b, c);
    float r_sep = hw_mul_then_add(a, b, c);
    union { float f; uint32_t u; } u_fma = { r_fma }, u_sep = { r_sep };
    int ok = (u_fma.u == 0x33800000u) && (u_sep.u == 0x00000000u);

    soc_uart_puts("  True-FMA Check : ");
    soc_uart_puts(ok ? "PASS" : "FAIL");
    soc_uart_puts(" | fmadd.s=0x");
    soc_uart_puthex(u_fma.u);
    soc_uart_puts(" (exp 0x33800000) | mul+add=0x");
    soc_uart_puthex(u_sep.u);
    soc_uart_puts("\n");
    return ok;
}

static void mat4_mul_fma(const float A[16], const float B[16], float C[16]) {
    for (int r = 0; r < 4; r++) {
        float a0 = A[r*4+0], a1 = A[r*4+1], a2 = A[r*4+2], a3 = A[r*4+3];
        for (int c = 0; c < 4; c++) {
            float acc = a0 * B[0*4+c];
            acc = hw_fmadd_s(a1, B[1*4+c], acc);
            acc = hw_fmadd_s(a2, B[2*4+c], acc);
            acc = hw_fmadd_s(a3, B[3*4+c], acc);
            C[r*4+c] = acc;
        }
    }
}

static float vec_dot256_fma(const float *x, const float *y) {
    float s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
    for (int i = 0; i < 256; i += 4) {
        s0 = hw_fmadd_s(x[i+0], y[i+0], s0);
        s1 = hw_fmadd_s(x[i+1], y[i+1], s1);
        s2 = hw_fmadd_s(x[i+2], y[i+2], s2);
        s3 = hw_fmadd_s(x[i+3], y[i+3], s3);
    }
    return (s0 + s1) + (s2 + s3);
}

static void fir32_f32_fma(const float *in, const float *coef, float *out, int n) {
    for (int i = 0; i < n; i++) {
        const float *p = &in[i];
        float s0 = 0.0f, s1 = 0.0f, s2 = 0.0f, s3 = 0.0f;
        for (int k = 0; k < 32; k += 4) {
            s0 = hw_fmadd_s(p[k+0], coef[k+0], s0);
            s1 = hw_fmadd_s(p[k+1], coef[k+1], s1);
            s2 = hw_fmadd_s(p[k+2], coef[k+2], s2);
            s3 = hw_fmadd_s(p[k+3], coef[k+3], s3);
        }
        out[i] = (s0 + s1) + (s2 + s3);
    }
}

static float g_x[288], g_y[256], g_coef[32], g_out[256];

int app_main(void) {
    soc_uart_puts("\n=== [06_FMA_BENCH] VexiiRiscv Single-Precision True IEEE-754 FMA ===\n");
    int all_ok = 1;
    all_ok &= test_fma_single_rounding();

    for (int i = 0; i < 288; i++) g_x[i] = (float)(i & 15) * 0.125f - 0.5f;
    for (int i = 0; i < 256; i++) g_y[i] = (float)((i * 3) & 15) * 0.0625f + 0.25f;
    for (int i = 0; i < 32;  i++) g_coef[i] = 0.03125f * (float)(16 - (i > 16 ? i - 16 : 16 - i));

    /* 1. 4x4 MatMul × 2000 (每次 128 FLOPs) */
    float A[16] = { 1,0.2f,-0.1f,0.5f, -0.2f,1,0.3f,-0.4f, 0.1f,-0.3f,1,0.2f, 0,0,0,1 };
    float B[16] = { 0.8f,-0.1f,0.2f,0.3f, 0.1f,0.9f,-0.2f,0.4f, -0.2f,0.2f,0.95f,-0.1f, 0,0,0,1 };
    float C[16];
    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();
    for (int k = 0; k < 2000; k++) {
        A[3] += 0.001f;
        mat4_mul_fma(A, B, C);
    }
    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();
    int ok1 = (C[15] > 0.99f && C[15] < 1.01f);
    soc_print_bench("MatMul4x4 FMA ", 2000u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok1);
    all_ok &= ok1;

    /* 2. 256-pt DotProduct × 1000 (每次 512 FLOPs) */
    float dot = 0.0f;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 1000; k++) dot += vec_dot256_fma(g_x, g_y);
    c1 = soc_mcycle(); i1 = soc_minstret();
    int ok2 = (dot > 1000.0f || dot < -1000.0f);
    soc_print_bench("Dot256-4x FMA ", 1000u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok2);
    all_ok &= ok2;

    /* 3. 32-tap F32 FIR (256 samples) × 20 (每次 16384 FLOPs) */
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 20; k++) fir32_f32_fma(g_x, g_coef, g_out, 256);
    c1 = soc_mcycle(); i1 = soc_minstret();
    int ok3 = (g_out[100] != 0.0f);
    soc_print_bench("FIR32-f32 FMA ", 20u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok3);
    all_ok &= ok3;

    soc_uart_puts(all_ok ? "  [06_FMA_BENCH] ALL PASS\n" : "  [06_FMA_BENCH] FAILED\n");
    return all_ok ? 0 : -1;
}
