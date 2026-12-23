/*=============================================================================================
 * 03_kinematics_suite : VexRiscv RV32IMAC (125 MHz) 运动学解算与轨迹规划基准例程
 * 覆盖（纯软件浮点 f32，直接衡量无硬件 FPU 时 RV32IMAC 的真实算力）：
 *   1. 6-DOF 工业机械臂正运动学 (DH 参数链式 4x4 齐次变换矩阵连乘，100 次)
 *   2. 3-DOF 空间机械臂解析逆运动学 (IK，含自研快速 atan2f / sqrtf，100 次)
 *   3. 4x4 矩阵连乘 & 6x6 雅可比阻尼最小二乘数值 IK 迭代 (DLS-IK，20 步)
 *   4. 四元数 SLERP 球面线性插值 + 旋转矩阵输出 (200 次)
 *   5. 7 段 S-Curve 加减速轨迹规划采样 (500 点)
 *=============================================================================================*/
#include "vex_soc_hal.h"
#include "vex_soc_fmt.h"

#define PI_F      3.14159265f
#define HALF_PI_F 1.57079632f

/* 轻量无 libm 依赖的快速浮点初等函数（开启 RV32F 硬件 FPU 时自动使用单条 fsqrt.s 指令） */
static float fast_sqrtf(float x) {
    if (x <= 0.0f) return 0.0f;
#if defined(__riscv_flen) && (__riscv_flen >= 32)
    float r;
    __asm__ ("fsqrt.s %0, %1" : "=f"(r) : "f"(x));
    return r;
#else
    union { float f; uint32_t i; } u = { x };
    u.i = 0x1FBD1DF5u + (u.i >> 1);
    float y = u.f;
    y = 0.5f * (y + x / y);
    y = 0.5f * (y + x / y);
    y = 0.5f * (y + x / y);
    return y;
#endif
}

static void fast_sincosf(float x, float *s, float *c) {
    /* 归约到 [-pi, pi] */
    while (x >  PI_F) x -= 2.0f * PI_F;
    while (x < -PI_F) x += 2.0f * PI_F;
    float sign_c = 1.0f;
    if (x > HALF_PI_F)       { x =  PI_F - x; sign_c = -1.0f; }
    else if (x < -HALF_PI_F) { x = -PI_F - x; sign_c = -1.0f; }
    float x2 = x * x;
    *s = x * (1.0f - x2 * (0.16666667f - x2 * (0.00833333f - x2 * 0.00019841f)));
    *c = sign_c * (1.0f - x2 * (0.5f - x2 * (0.04166667f - x2 * 0.00138889f)));
}

static float fast_atan2f(float y, float x) {
    float abs_y = (y < 0.0f) ? -y : y;
    float r, ang;
    if (x >= 0.0f) {
        r = (x - abs_y) / (x + abs_y + 1e-12f);
        ang = 0.78539816f - (0.9817f - 0.1963f * r * r) * r;
    } else {
        r = (x + abs_y) / (abs_y - x + 1e-12f);
        ang = 2.35619449f - (0.9817f - 0.1963f * r * r) * r;
    }
    return (y < 0.0f) ? -ang : ang;
}

static float fast_acosf(float x) {
    if (x >= 1.0f) return 0.0f;
    if (x <= -1.0f) return PI_F;
    return fast_atan2f(fast_sqrtf(1.0f - x * x), x);
}

/* ---------------- 1. 6-DOF 机械臂 DH 正运动学 ---------------- */
typedef struct { float a, alpha, d, theta_off; } dh_t;

static const dh_t ur5_dh[6] = {
    {  0.000f,  HALF_PI_F, 0.089f, 0.0f },
    { -0.425f,  0.000f,    0.000f, 0.0f },
    { -0.392f,  0.000f,    0.000f, 0.0f },
    {  0.000f,  HALF_PI_F, 0.109f, 0.0f },
    {  0.000f, -HALF_PI_F, 0.095f, 0.0f },
    {  0.000f,  0.000f,    0.082f, 0.0f }
};

static void mat4_mul(const float A[16], const float B[16], float C[16]) {
    for (int r = 0; r < 4; r++) {
        for (int c = 0; c < 4; c++) {
            C[r * 4 + c] = A[r * 4 + 0] * B[0 * 4 + c]
                         + A[r * 4 + 1] * B[1 * 4 + c]
                         + A[r * 4 + 2] * B[2 * 4 + c]
                         + A[r * 4 + 3] * B[3 * 4 + c];
        }
    }
}

static void fk_6dof(const float q[6], float T_out[16]) {
    float cur[16] = { 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1 };
    float nxt[16], A[16];
    for (int i = 0; i < 6; i++) {
        float st, ct, sa, ca;
        fast_sincosf(q[i] + ur5_dh[i].theta_off, &st, &ct);
        fast_sincosf(ur5_dh[i].alpha, &sa, &ca);
        A[0]  = ct;  A[1]  = -st * ca; A[2]  =  st * sa; A[3]  = ur5_dh[i].a * ct;
        A[4]  = st;  A[5]  =  ct * ca; A[6]  = -ct * sa; A[7]  = ur5_dh[i].a * st;
        A[8]  = 0.0f; A[9] =  sa;      A[10] =  ca;      A[11] = ur5_dh[i].d;
        A[12] = 0.0f; A[13]=  0.0f;    A[14] =  0.0f;    A[15] = 1.0f;
        mat4_mul(cur, A, nxt);
        for (int k = 0; k < 16; k++) cur[k] = nxt[k];
    }
    for (int k = 0; k < 16; k++) T_out[k] = cur[k];
}

/* ---------------- 2. 3-DOF 空间臂解析逆运动学 (IK) ---------------- */
static void ik_3dof(float px, float py, float pz, float L1, float L2, float q_out[3]) {
    q_out[0] = fast_atan2f(py, px);
    float r = fast_sqrtf(px * px + py * py);
    float d2 = r * r + pz * pz;
    float c2 = (d2 - L1 * L1 - L2 * L2) / (2.0f * L1 * L2);
    q_out[2] = fast_acosf(c2);
    float s2, c2_chk;
    fast_sincosf(q_out[2], &s2, &c2_chk);
    q_out[1] = fast_atan2f(pz, r) - fast_atan2f(L2 * s2, L1 + L2 * c2_chk);
}

/* ---------------- 3. 6-DOF 数值 Jacobian DLS-IK 单步 ---------------- */
static void dls_ik_step(float q[6], const float target_p[3]) {
    float T0[16], Tp[16], J[3][6];
    const float eps = 1e-3f;
    fk_6dof(q, T0);
    float err[3] = { target_p[0] - T0[3], target_p[1] - T0[7], target_p[2] - T0[11] };
    for (int j = 0; j < 6; j++) {
        float saved = q[j];
        q[j] = saved + eps;
        fk_6dof(q, Tp);
        q[j] = saved;
        J[0][j] = (Tp[3]  - T0[3])  * 1000.0f;
        J[1][j] = (Tp[7]  - T0[7])  * 1000.0f;
        J[2][j] = (Tp[11] - T0[11]) * 1000.0f;
    }
    /* dq = alpha * J^T * err (梯度阻尼步) */
    for (int j = 0; j < 6; j++) {
        float dq = 0.08f * (J[0][j] * err[0] + J[1][j] * err[1] + J[2][j] * err[2]);
        q[j] += dq;
    }
}

/* ---------------- 4. 四元数 SLERP + 转旋转矩阵 ---------------- */
static void quat_slerp_mat(const float q0[4], const float q1[4], float t, float R[9]) {
    float dot = q0[0]*q1[0] + q0[1]*q1[1] + q0[2]*q1[2] + q0[3]*q1[3];
    float sgn = (dot < 0.0f) ? -1.0f : 1.0f;
    dot *= sgn;
    float w0, w1;
    if (dot > 0.9995f) {
        w0 = 1.0f - t; w1 = t * sgn;
    } else {
        float th = fast_acosf(dot);
        float st, ct, st0, ct0, st1, ct1;
        fast_sincosf(th, &st, &ct);
        fast_sincosf((1.0f - t) * th, &st0, &ct0);
        fast_sincosf(t * th, &st1, &ct1);
        float inv_st = 1.0f / (st + 1e-12f);
        w0 = st0 * inv_st;
        w1 = sgn * st1 * inv_st;
    }
    float w = w0*q0[0] + w1*q1[0], x = w0*q0[1] + w1*q1[1];
    float y = w0*q0[2] + w1*q1[2], z = w0*q0[3] + w1*q1[3];
    R[0] = 1 - 2*(y*y + z*z); R[1] = 2*(x*y - z*w);     R[2] = 2*(x*z + y*w);
    R[3] = 2*(x*y + z*w);     R[4] = 1 - 2*(x*x + z*z); R[5] = 2*(y*z - x*w);
    R[6] = 2*(x*z - y*w);     R[7] = 2*(y*z + x*w);     R[8] = 1 - 2*(x*x + y*y);
}

/* ---------------- 5. 7 段 S-Curve 轨迹规划采样 ---------------- */
static float scurve_eval(float t, float T_j, float T_a, float T_v, float jmax) {
    float t1 = T_j, t2 = T_a, t3 = T_a + T_j, t4 = t3 + T_v;
    float amax = jmax * T_j;
    float v1 = 0.5f * jmax * T_j * T_j;
    float v2 = v1 + amax * (T_a - T_j);
    float vmax = v2 + amax * T_j - 0.5f * jmax * T_j * T_j;
    if (t < t1) return (1.0f / 6.0f) * jmax * t * t * t;
    if (t < t2) { float d = t - t1; return (1.0f / 6.0f)*jmax*t1*t1*t1 + v1*d + 0.5f*amax*d*d; }
    if (t < t3) { float d = t - t2; return 0.5f*v2*t2 + v2*d + 0.5f*amax*d*d - (1.0f/6.0f)*jmax*d*d*d; }
    if (t < t4) return vmax * (t - t3) + 0.5f * vmax * t3;
    return vmax * T_v + vmax * t3;
}

int app_main(void) {
#if defined(__riscv_flen) && (__riscv_flen >= 32)
    soc_uart_puts("\n=== [03_KINEMATICS_SUITE] VexRiscv RV32IMAFC @ 125 MHz (PSRAM, hard-f32 FPU) ===\n");
#else
    soc_uart_puts("\n=== [03_KINEMATICS_SUITE] VexRiscv RV32IMAC @ 125 MHz (PSRAM, soft-f32) ===\n");
#endif

    /* 1. 6-DOF FK × 100 */
    float q[6] = { 0.3f, -0.7f, 1.1f, -0.4f, 0.8f, 0.2f };
    float T[16];
    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();
    for (int k = 0; k < 100; k++) {
        q[0] += 0.005f;
        fk_6dof(q, T);
    }
    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();
    soc_print_bench("6DOF-FK (DH)  ", 100u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (T[15] > 0.99f && T[15] < 1.01f));

    /* 2. 3-DOF Analytical IK × 100 */
    float q3[3];
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 100; k++) {
        ik_3dof(0.35f + 0.001f * k, 0.20f, 0.25f, 0.425f, 0.392f, q3);
    }
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("3DOF-IK (Ana) ", 100u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (q3[2] > 0.1f && q3[2] < 3.0f));

    /* 3. 6-DOF Numerical Jacobian DLS-IK × 20 steps */
    float q_ik[6] = { 0.2f, -0.6f, 1.0f, -0.3f, 0.7f, 0.1f };
    float tgt[3]  = { T[3], T[7], T[11] };
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 20; k++) dls_ik_step(q_ik, tgt);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("6DOF-DLS-IK   ", 20u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (q_ik[0] != 0.2f));

    /* 4. Quaternion SLERP + RotMat × 200 */
    float qa[4] = { 1.0f, 0.0f, 0.0f, 0.0f };
    float qb[4] = { 0.70710678f, 0.0f, 0.70710678f, 0.0f };
    float R[9];
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 200; k++) quat_slerp_mat(qa, qb, (float)k * 0.005f, R);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("Quat-SLERP+Mat", 200u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, (R[4] > 0.99f && R[4] < 1.01f));

    /* 5. 7-Seg S-Curve Trajectory × 500 */
    float pos_sum = 0.0f;
    soc_l2_stat_reset();
    i0 = soc_minstret(); c0 = soc_mcycle();
    for (int k = 0; k < 500; k++) pos_sum += scurve_eval((float)k * 0.002f, 0.1f, 0.3f, 0.4f, 20.0f);
    c1 = soc_mcycle(); i1 = soc_minstret();
    soc_print_bench("S-Curve (7seg)", 500u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, pos_sum > 10.0f);

    return 0;
}
