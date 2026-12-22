/*=============================================================================================
 * 02_control_suite : VexRiscv RV32IMAC (125 MHz) 实时控制算法基准例程
 * 覆盖：
 *   1. 抗饱和 PID 闭环控制（Q16.16 定点，1000 步）
 *   2. 永磁同步电机 FOC 核心电流环（Clarke + Park + Id/Iq PI + InvPark + SVPWM，Q15，1000 步）
 *   3. 2 状态卡尔曼滤波（Kalman Filter 位置+速度估计，Q16.16 定点 vs 软浮点 float，500 步）
 *   4. 4 状态 LQR 线性二次型状态反馈控制（u = -K*x + 离散模型推进，Q16.16，1000 步）
 *=============================================================================================*/
#include "vex_soc_hal.h"
#include "vex_soc_fmt.h"

static inline int32_t q16_mul(int32_t a, int32_t b) {
    return (int32_t)(((int64_t)a * (int64_t)b) >> 16);
}

static inline int32_t clamp32(int32_t v, int32_t lo, int32_t hi) {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

/* ---------------- 1. 抗饱和 PID 控制器 (Q16.16) ---------------- */
typedef struct {
    int32_t kp, ki, kd;
    int32_t integ, prev_err;
    int32_t out_min, out_max;
} pid_q16_t;

static int32_t pid_step(pid_q16_t *p, int32_t ref, int32_t meas) {
    int32_t err = ref - meas;
    int32_t p_term = q16_mul(p->kp, err);
    int32_t d_term = q16_mul(p->kd, err - p->prev_err);
    p->prev_err = err;
    int32_t integ_next = clamp32(p->integ + q16_mul(p->ki, err), p->out_min, p->out_max);
    int32_t u = p_term + integ_next + d_term;
    if (u > p->out_max) {
        u = p->out_max;
    } else if (u < p->out_min) {
        u = p->out_min;
    } else {
        p->integ = integ_next;
    }
    return u;
}

/* ---------------- 2. 电机 FOC 核心环路 (Clarke + Park + 2xPI + InvPark + SVPWM, Q15) ---------------- */
#define INV_SQRT3_Q15 18919 /* 1/sqrt(3) * 32768 */
#define SQRT3_2_Q15   28378 /* sqrt(3)/2 * 32768 */

typedef struct {
    int32_t id_integ, iq_integ;
    int32_t pwm_a, pwm_b, pwm_c;
} foc_state_t;

static void foc_step_q15(foc_state_t *f, int32_t ia, int32_t ib,
                         int32_t sin_t, int32_t cos_t, int32_t iq_ref) {
    /* Clarke */
    int32_t ialpha = ia;
    int32_t ibeta  = ((ia + (ib << 1)) * INV_SQRT3_Q15) >> 15;
    /* Park */
    int32_t id = ( ialpha * cos_t + ibeta * sin_t) >> 15;
    int32_t iq = (-ialpha * sin_t + ibeta * cos_t) >> 15;
    /* Id / Iq PI */
    int32_t ed = 0 - id;
    int32_t eq = iq_ref - iq;
    f->id_integ = clamp32(f->id_integ + (ed >> 4), -24000, 24000);
    f->iq_integ = clamp32(f->iq_integ + (eq >> 4), -24000, 24000);
    int32_t vd = clamp32((ed >> 1) + f->id_integ, -28000, 28000);
    int32_t vq = clamp32((eq >> 1) + f->iq_integ, -28000, 28000);
    /* Inverse Park */
    int32_t valpha = (vd * cos_t - vq * sin_t) >> 15;
    int32_t vbeta  = (vd * sin_t + vq * cos_t) >> 15;
    /* SVPWM (中点注入等价法，零除法) */
    int32_t va = valpha;
    int32_t vb = (-valpha >> 1) + ((SQRT3_2_Q15 * vbeta) >> 15);
    int32_t vc = (-valpha >> 1) - ((SQRT3_2_Q15 * vbeta) >> 15);
    int32_t vmin = (va < vb) ? ((va < vc) ? va : vc) : ((vb < vc) ? vb : vc);
    int32_t vmax = (va > vb) ? ((va > vc) ? va : vc) : ((vb > vc) ? vb : vc);
    int32_t vcom = (vmin + vmax) >> 1;
    f->pwm_a = 16384 + ((va - vcom) >> 1);
    f->pwm_b = 16384 + ((vb - vcom) >> 1);
    f->pwm_c = 16384 + ((vc - vcom) >> 1);
}

/* ---------------- 3. 2 状态卡尔曼滤波 (定点 Q16.16 与 软浮点 float 对比) ---------------- */
typedef struct {
    int32_t x0, x1;
    int32_t p00, p01, p10, p11;
} kf_q16_t;

static int32_t kf_step_q16(kf_q16_t *k, int32_t z, int32_t dt) {
    /* 预测: x = F*x, P = F*P*F' + Q */
    k->x0 += q16_mul(dt, k->x1);
    int32_t p00 = k->p00 + q16_mul(dt, k->p10 + k->p01) + q16_mul(q16_mul(dt, dt), k->p11) + 65;
    int32_t p01 = k->p01 + q16_mul(dt, k->p11);
    int32_t p10 = k->p10 + q16_mul(dt, k->p11);
    int32_t p11 = k->p11 + 196;
    /* 更新: S = P00 + R, K = P[:,0]/S */
    int32_t s = p00 + 6553; /* R = 0.1 */
    int32_t k0 = (int32_t)(((int64_t)p00 << 16) / s);
    int32_t k1 = (int32_t)(((int64_t)p10 << 16) / s);
    int32_t y  = z - k->x0;
    k->x0 += q16_mul(k0, y);
    k->x1 += q16_mul(k1, y);
    k->p00 = p00 - q16_mul(k0, p00);
    k->p01 = p01 - q16_mul(k0, p01);
    k->p10 = p10 - q16_mul(k1, p00);
    k->p11 = p11 - q16_mul(k1, p01);
    return k->x0;
}

typedef struct {
    float x0, x1;
    float p00, p01, p10, p11;
} kf_f32_t;

static float kf_step_f32(kf_f32_t *k, float z, float dt) {
    k->x0 += dt * k->x1;
    float p00 = k->p00 + dt * (k->p10 + k->p01) + dt * dt * k->p11 + 0.001f;
    float p01 = k->p01 + dt * k->p11;
    float p10 = k->p10 + dt * k->p11;
    float p11 = k->p11 + 0.003f;
    float inv_s = 1.0f / (p00 + 0.1f);
    float k0 = p00 * inv_s;
    float k1 = p10 * inv_s;
    float y  = z - k->x0;
    k->x0 += k0 * y;
    k->x1 += k1 * y;
    k->p00 = p00 - k0 * p00;
    k->p01 = p01 - k0 * p01;
    k->p10 = p10 - k1 * p00;
    k->p11 = p11 - k1 * p01;
    return k->x0;
}

/* ---------------- 4. 4 状态 LQR 状态反馈控制 (Q16.16) ---------------- */
static const int32_t lqr_K[4] = { 98304, 49152, -131072, -32768 };

static int32_t lqr4_step(int32_t x[4]) {
    int32_t u = -(q16_mul(lqr_K[0], x[0]) + q16_mul(lqr_K[1], x[1])
                + q16_mul(lqr_K[2], x[2]) + q16_mul(lqr_K[3], x[3]));
    u = clamp32(u, -655360, 655360);
    /* 离散状态推进 (dt=1ms) */
    x[0] += x[1] >> 10;
    x[1] += (u - (x[1] >> 2)) >> 10;
    x[2] += x[3] >> 10;
    x[3] += ((x[2] >> 1) - (u >> 2)) >> 10;
    return u;
}

int app_main(void) {
    soc_uart_puts("\n=== [02_CONTROL_SUITE] VexRiscv RV32IMAC @ 125 MHz (PSRAM) ===\n");

    /* 1. PID × 1000 */
    pid_q16_t pid = { 131072, 16384, 32768, 0, 0, -655360, 655360 };
    int32_t plant = 0, u_sum = 0;
    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();
    for (int k = 0; k < 1000; k++) {
        int32_t u = pid_step(&pid, 65536, plant);
        plant += (u - plant) >> 4;
        u_sum += u;
    }
    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();
    soc_print_bench("PID-AntiWindup", 1000u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (plant > 60000 && plant < 70000));

    /* 2. FOC Core Loop × 1000 */
    foc_state_t foc = { 0, 0, 0, 0, 0 };
    int32_t sin_t = 0, cos_t = 32767;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 1000; k++) {
        /* 递推旋转角度 */
        int32_t ns = (sin_t * 32752 + cos_t * 1029) >> 15;
        int32_t nc = (cos_t * 32752 - sin_t * 1029) >> 15;
        sin_t = ns; cos_t = nc;
        foc_step_q15(&foc, 8000, -4000, sin_t, cos_t, 12000);
    }
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("FOC+SVPWM Q15 ", 1000u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (foc.pwm_a > 0 && foc.pwm_a < 32768));

    /* 3a. Kalman Filter Q16.16 × 500 */
    kf_q16_t kq = { 0, 0, 65536, 0, 0, 65536 };
    int32_t est_q = 0;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 500; k++) {
        int32_t z = (k * 655) + ((k & 1) ? 200 : -200);
        est_q = kf_step_q16(&kq, z, 655);
    }
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("Kalman-2D Q16 ", 500u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, est_q > 300000);

    /* 3b. Kalman Filter Soft-Float f32 × 500 */
    kf_f32_t kf = { 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 1.0f };
    float est_f = 0.0f;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 500; k++) {
        float z = (float)k * 0.01f + ((k & 1) ? 0.003f : -0.003f);
        est_f = kf_step_f32(&kf, z, 0.01f);
    }
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("Kalman-2D f32 ", 500u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (est_f > 4.5f && est_f < 5.5f));

    /* 4. 4-State LQR × 1000 */
    int32_t x[4] = { 65536, 0, 16384, 0 };
    int32_t lqr_u = 0;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 1000; k++) lqr_u ^= lqr4_step(x);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("LQR-4State Q16", 1000u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, lqr_u != 0);

    (void)u_sum;
    return 0;
}
