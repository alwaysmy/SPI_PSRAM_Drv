/*=============================================================================================
 * 01_dsp_suite : VexRiscv RV32IMAC (125 MHz) 数字信号处理算法基准例程
 * 覆盖：
 *   1. 256 点 Radix-2 Cooley-Tukey FFT（Q15 定点，含比特反转与频谱峰值校验）
 *   2. 64 阶 FIR 低通滤波器（Q15 定点，256 采样点）
 *   3. 4 级级联 IIR Biquad 滤波器（Direct Form I, Q15/Q30，256 采样点）
 *   4. Goertzel 单频点检测 + 正交数字锁相放大器 (DLIA, 256 采样点)
 *   5. 32-bit CORDIC 旋转/向量模式（1000 次 sin/cos + atan2）
 *=============================================================================================*/
#include "vex_soc_hal.h"
#include "vex_soc_fmt.h"

/* ---------------- 1. 32-bit CORDIC (Q30 角度/幅值，16 级迭代) ---------------- */
/* 角度表示：2^32 = 360 deg (即 0x40000000 = 90 deg, 0x80000000 = 180 deg) */
static const int32_t cordic_atan_tbl[16] = {
    536870912, 316933406, 167458907, 85004756,
    42667331,  21354465,  10679838,  5340245,
    2670163,   1335087,   667544,    333772,
    166886,    83443,     41722,     20861
};
/* K = 0.607252935 * 2^15 = 19898 */
#define CORDIC_K_Q15 19898

static void cordic_sincos_q15(uint32_t phase, int16_t *out_sin, int16_t *out_cos) {
    int32_t x = CORDIC_K_Q15 << 12; /* Q27 内部精度 */
    int32_t y = 0;
    int32_t z = (int32_t)phase;
    /* 象限折叠到 [-90, +90] deg */
    uint32_t quad = phase >> 30;
    if (quad == 1u) {
        z = (int32_t)(phase - 0x40000000u);
        int32_t t = x; x = -y; y = t;
    } else if (quad == 2u) {
        z = (int32_t)(phase - 0x80000000u);
        x = -x; y = -y;
    } else if (quad == 3u) {
        z = (int32_t)(phase - 0xC0000000u);
        int32_t t = x; x = y; y = -t;
    }
    for (int i = 0; i < 16; i++) {
        int32_t dx = x >> i;
        int32_t dy = y >> i;
        if (z >= 0) {
            x -= dy; y += dx; z -= cordic_atan_tbl[i];
        } else {
            x += dy; y -= dx; z += cordic_atan_tbl[i];
        }
    }
    *out_cos = (int16_t)(x >> 12);
    *out_sin = (int16_t)(y >> 12);
}

static int32_t cordic_atan2_q32(int32_t y, int32_t x) {
    int32_t z = 0;
    if (x < 0) {
        x = -x; y = -y;
        z = (y >= 0) ? (int32_t)0x80000000u : (int32_t)0x80000000u;
    }
    for (int i = 0; i < 16; i++) {
        int32_t dx = x >> i;
        int32_t dy = y >> i;
        if (y < 0) {
            x -= dy; y += dx; z -= cordic_atan_tbl[i];
        } else {
            x += dy; y -= dx; z += cordic_atan_tbl[i];
        }
    }
    return z;
}

/* ---------------- 2. 256 点 Radix-2 FFT (Q15) ---------------- */
#define FFT_N 256
static int16_t fft_re[FFT_N], fft_im[FFT_N];
static int16_t tw_cos[FFT_N / 2], tw_sin[FFT_N / 2];

static void fft_init_twiddle(void) {
    for (int i = 0; i < FFT_N / 2; i++) {
        uint32_t ph = (uint32_t)i * (0x100000000ULL / FFT_N);
        int16_t s, c;
        cordic_sincos_q15(ph, &s, &c);
        tw_cos[i] = c;
        tw_sin[i] = (int16_t)(-s); /* W_N^k = cos - j*sin */
    }
}

static void fft256_q15(int16_t *re, int16_t *im) {
    /* 比特反转重排 */
    int j = 0;
    for (int i = 1; i < FFT_N - 1; i++) {
        int bit = FFT_N >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            int16_t tr = re[i]; re[i] = re[j]; re[j] = tr;
            int16_t ti = im[i]; im[i] = im[j]; im[j] = ti;
        }
    }
    /* 8 级蝶形运算（每级右移 1 位防 Q15 溢出） */
    for (int len = 2, step = FFT_N / 2; len <= FFT_N; len <<= 1, step >>= 1) {
        int half = len >> 1;
        for (int i = 0; i < FFT_N; i += len) {
            int tw_idx = 0;
            for (int k = 0; k < half; k++) {
                int16_t wr = tw_cos[tw_idx];
                int16_t wi = tw_sin[tw_idx];
                tw_idx += step;

                int idx1 = i + k;
                int idx2 = idx1 + half;
                int32_t xr = re[idx2], xi = im[idx2];
                int32_t tr = (xr * wr - xi * wi) >> 15;
                int32_t ti = (xr * wi + xi * wr) >> 15;

                int32_t ur = re[idx1], ui = im[idx1];
                re[idx1] = (int16_t)((ur + tr) >> 1);
                im[idx1] = (int16_t)((ui + ti) >> 1);
                re[idx2] = (int16_t)((ur - tr) >> 1);
                im[idx2] = (int16_t)((ui - ti) >> 1);
            }
        }
    }
}

/* ---------------- 3. 64 阶 FIR 滤波器 (Q15, 256 采样) ---------------- */
#define FIR_TAPS 64
#define SIG_LEN  256
static int16_t fir_coef[FIR_TAPS];
static int16_t sig_in[SIG_LEN + FIR_TAPS];
static int16_t sig_out[SIG_LEN];

static void fir64_q15(const int16_t *in, int16_t *out, int n) {
    for (int i = 0; i < n; i++) {
        int32_t acc = 0;
        const int16_t *p = &in[i];
        for (int k = 0; k < FIR_TAPS; k++) {
            acc += (int32_t)p[k] * (int32_t)fir_coef[k];
        }
        out[i] = (int16_t)(acc >> 15);
    }
}

/* ---------------- 4. 4 级级联 IIR Biquad (Q14 系数, 256 采样) ---------------- */
typedef struct {
    int32_t b0, b1, b2, a1, a2;
    int32_t x1, x2, y1, y2;
} biquad_t;

static biquad_t bq[4];

static void iir4_biquad(const int16_t *in, int16_t *out, int n) {
    for (int i = 0; i < n; i++) {
        int32_t x = (int32_t)in[i];
        for (int s = 0; s < 4; s++) {
            biquad_t *q = &bq[s];
            int32_t y = (q->b0 * x + q->b1 * q->x1 + q->b2 * q->x2
                       - q->a1 * q->y1 - q->a2 * q->y2) >> 14;
            q->x2 = q->x1; q->x1 = x;
            q->y2 = q->y1; q->y1 = y;
            x = y;
        }
        out[i] = (int16_t)x;
    }
}

/* ---------------- 5. 正交数字锁相放大器 (DLIA: NCO 混频 + 2 阶 EMA) ---------------- */
static void dlia_process(const int16_t *in, int n, uint32_t phase_inc,
                         int32_t *out_i, int32_t *out_q) {
    uint32_t ph = 0;
    int32_t i1 = 0, i2 = 0, q1 = 0, q2 = 0;
    for (int k = 0; k < n; k++) {
        int16_t s, c;
        cordic_sincos_q15(ph, &s, &c);
        ph += phase_inc;
        int32_t x = in[k];
        int32_t mi = (x * c) >> 15;
        int32_t mq = (x * s) >> 15;
        i1 += (mi - i1) >> 4;
        i2 += (i1 - i2) >> 4;
        q1 += (mq - q1) >> 4;
        q2 += (q1 - q2) >> 4;
    }
    *out_i = i2;
    *out_q = q2;
}

int app_main(void) {
    soc_uart_puts("\n=== [01_DSP_SUITE] VexRiscv RV32IMAC @ 125 MHz (PSRAM) ===\n");

    fft_init_twiddle();
    for (int i = 0; i < FIR_TAPS; i++) fir_coef[i] = (int16_t)(512 - ((i - 32) * (i - 32) >> 2));
    for (int i = 0; i < SIG_LEN + FIR_TAPS; i++) {
        int16_t s, c;
        cordic_sincos_q15((uint32_t)i * (0x100000000ULL / 16u), &s, &c); /* bin 16 正弦波 */
        sig_in[i] = s >> 1;
    }
    for (int s = 0; s < 4; s++) {
        bq[s].b0 = 1100; bq[s].b1 = 2200; bq[s].b2 = 1100;
        bq[s].a1 = -18000; bq[s].a2 = 6016;
        bq[s].x1 = bq[s].x2 = bq[s].y1 = bq[s].y2 = 0;
    }

    /* 1. 256-pt Radix-2 FFT × 20 */
    int peak_bin = 0;
    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();
    for (int r = 0; r < 20; r++) {
        for (int k = 0; k < FFT_N; k++) { fft_re[k] = sig_in[k]; fft_im[k] = 0; }
        fft256_q15(fft_re, fft_im);
    }
    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();
    int32_t best_mag = -1;
    for (int k = 1; k < FFT_N / 2; k++) {
        int32_t m = (int32_t)fft_re[k] * fft_re[k] + (int32_t)fft_im[k] * fft_im[k];
        if (m > best_mag) { best_mag = m; peak_bin = k; }
    }
    soc_print_bench("FFT-256 Q15   ", 20u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, peak_bin == 16);

    /* 2. 64-tap FIR (256 samples) × 20 */
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int r = 0; r < 20; r++) fir64_q15(sig_in, sig_out, SIG_LEN);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("FIR-64 (256pt)", 20u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, sig_out[128] != 0);

    /* 3. 4-stage IIR Biquad (256 samples) × 50 */
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int r = 0; r < 50; r++) iir4_biquad(sig_in, sig_out, SIG_LEN);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("IIR-4xBQ(256p)", 50u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, sig_out[200] != 0);

    /* 4. DLIA Quadrature Lock-In (256 samples) × 20 */
    int32_t li_i = 0, li_q = 0;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int r = 0; r < 20; r++) dlia_process(sig_in, SIG_LEN, (uint32_t)(0x100000000ULL / 16u), &li_i, &li_q);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("DLIA-IQ(256pt)", 20u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (li_i * li_i + li_q * li_q) > 10000);

    /* 5. CORDIC sin/cos + atan2 × 1000 */
    int32_t csink = 0;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 1000; k++) {
        int16_t s, c;
        cordic_sincos_q15((uint32_t)k * 4294967u, &s, &c);
        csink ^= cordic_atan2_q32(s, c);
    }
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("CORDIC sc+at2 ", 1000u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, csink != 0);

    soc_uart_puts("  (FFT peak_bin="); soc_put_s32(peak_bin);
    soc_uart_puts(", DLIA I="); soc_put_s32(li_i);
    soc_uart_puts(" Q="); soc_put_s32(li_q); soc_uart_puts(")\n");
    return 0;
}
