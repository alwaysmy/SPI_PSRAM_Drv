/*=============================================================================================
 * 04_big_ram_suite : 必须依赖大内存（1 MiB ~ 6 MiB 连续空间）的算法基准例程
 * 充分利用 8 MiB 连续 PSRAM（常规 MCU 如 STM32H743 仅 512 KB 连续 AXI SRAM 无法直接容纳）：
 *   1. 65536 点 (64K) 高分辨率 Radix-2 FFT（Q15 定点，含旋转因子与频谱峰值校验，~512 KB 工作集）
 *   2. 1024×1024 (1 MPixel) 2D 图像 3×3 Sobel 边缘检测（1 MiB 输入 + 1 MiB 输出 = 2.0 MiB）
 *   3. 512×512 机器人栅格地图 A* 最短路径规划（地图 + g_cost + parent + 二叉堆 = ~3.25 MiB）
 *   4. 768K 元素 (786,432 × u32) LSD 基数排序（3 MiB 源 + 3 MiB 缓冲 = 6.0 MiB 连续空间）
 *=============================================================================================*/
#include "vex_soc_hal.h"
#include "vex_soc_fmt.h"

/* PSRAM 大内存工作区基址（[0x8004_0000, 0x807F_0000) 共 7.68 MiB 连续可用） */
#define ARENA_BASE 0x80040000u

/* ---------------- 辅助：CORDIC 生成 64K FFT 旋转因子 ---------------- */
static const int32_t cordic_atan_tbl[16] = {
    536870912, 316933406, 167458907, 85004756,
    42667331,  21354465,  10679838,  5340245,
    2670163,   1335087,   667544,    333772,
    166886,    83443,     41722,     20861
};

static void cordic_sincos_q15(uint32_t phase, int16_t *out_sin, int16_t *out_cos) {
    int32_t x = 19898 << 12;
    int32_t y = 0;
    int32_t z = (int32_t)phase;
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
        if (z >= 0) { x -= dy; y += dx; z -= cordic_atan_tbl[i]; }
        else        { x += dy; y -= dx; z += cordic_atan_tbl[i]; }
    }
    *out_cos = (int16_t)(x >> 12);
    *out_sin = (int16_t)(y >> 12);
}

/* ---------------- 1. 65536 点 (64K) 高分辨率 FFT (Q15, 384 KB 工作集) ---------------- */
#define BIG_FFT_N 65536

typedef struct {
    int16_t re;
    int16_t im;
} cplx16_t;

static int run_fft64k(void) {
    /* 交错存储 cplx16_t + 非 64KB 整数倍错位偏移，消除 1-way Direct-Mapped L1/L2 组冲突抖动 */
    cplx16_t *buf = (cplx16_t *)(uintptr_t)(ARENA_BASE + 0x000000u); /* 256 KB */
    cplx16_t *tw  = (cplx16_t *)(uintptr_t)(ARENA_BASE + 0x040200u); /* 128 KB (错开 8 个 Cache Line) */

    /* 初始化旋转因子与单频测试信号（bin = 1234） */
    for (int i = 0; i < BIG_FFT_N / 2; i++) {
        int16_t s, c;
        cordic_sincos_q15((uint32_t)i << 16, &s, &c);
        tw[i].re = c;
        tw[i].im = (int16_t)(-s);
    }
    for (int i = 0; i < BIG_FFT_N; i++) {
        int16_t s, c;
        cordic_sincos_q15((uint32_t)(i * 1234) << 16, &s, &c);
        buf[i].re = s;
        buf[i].im = 0;
    }

    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();

    /* 比特反转 */
    int j = 0;
    for (int i = 1; i < BIG_FFT_N - 1; i++) {
        int bit = BIG_FFT_N >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) {
            cplx16_t t = buf[i]; buf[i] = buf[j]; buf[j] = t;
        }
    }
    /* 16 级蝶形运算（每级右移 1 位防 Q15 溢出，终值峰值 ≈ 16384） */
    for (int len = 2, step = BIG_FFT_N / 2; len <= BIG_FFT_N; len <<= 1, step >>= 1) {
        int half = len >> 1;
        for (int i = 0; i < BIG_FFT_N; i += len) {
            int tw_idx = 0;
            for (int k = 0; k < half; k++) {
                int32_t wr = tw[tw_idx].re;
                int32_t wi = tw[tw_idx].im;
                tw_idx += step;
                int idx1 = i + k;
                int idx2 = idx1 + half;
                int32_t xr = buf[idx2].re, xi = buf[idx2].im;
                int32_t tr = (xr * wr - xi * wi) >> 15;
                int32_t ti = (xr * wi + xi * wr) >> 15;
                int32_t ur = buf[idx1].re, ui = buf[idx1].im;
                buf[idx1].re = (int16_t)((ur + tr) >> 1);
                buf[idx1].im = (int16_t)((ui + ti) >> 1);
                buf[idx2].re = (int16_t)((ur - tr) >> 1);
                buf[idx2].im = (int16_t)((ui - ti) >> 1);
            }
        }
    }

    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();

    int peak_bin = 0;
    int32_t best = -1;
    for (int k = 1; k < BIG_FFT_N / 2; k++) {
        int32_t r = buf[k].re, m_im = buf[k].im;
        int32_t m = r * r + m_im * m_im;
        if (m > best) { best = m; peak_bin = k; }
    }
    int ok = (peak_bin == 1234);
    soc_print_bench("FFT-64K (384KB)", 1u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok);
    return ok;
}

/* ---------------- 2. 1024x1024 (1 MPixel) 2D Sobel 边缘检测 (2.0 MiB) ---------------- */
#define IMG_W 1024
#define IMG_H 1024

static int run_sobel_1mp(void) {
    uint8_t *src = (uint8_t *)(uintptr_t)(ARENA_BASE + 0x000000u); /* 1 MiB */
    uint8_t *dst = (uint8_t *)(uintptr_t)(ARENA_BASE + 0x100000u); /* 1 MiB */

    /* 生成含中心亮方块 (256..767) 的 1024×1024 灰度图 */
    for (int y = 0; y < IMG_H; y++) {
        uint8_t *row = src + y * IMG_W;
        uint32_t in_y = (uint32_t)(y - 256) < 512u;
        for (int x = 0; x < IMG_W; x++) {
            uint32_t in_x = (uint32_t)(x - 256) < 512u;
            row[x] = (in_y && in_x) ? 200u : 20u;
        }
    }

    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();

    uint32_t edge_cnt = 0;
    for (int y = 1; y < IMG_H - 1; y++) {
        const uint8_t *r0 = src + (y - 1) * IMG_W;
        const uint8_t *r1 = src + y * IMG_W;
        const uint8_t *r2 = src + (y + 1) * IMG_W;
        uint8_t *out = dst + y * IMG_W;
        for (int x = 1; x < IMG_W - 1; x++) {
            int32_t gx = -r0[x - 1] + r0[x + 1]
                         - 2 * r1[x - 1] + 2 * r1[x + 1]
                         - r2[x - 1] + r2[x + 1];
            int32_t gy = -r0[x - 1] - 2 * r0[x] - r0[x + 1]
                         + r2[x - 1] + 2 * r2[x] + r2[x + 1];
            if (gx < 0) gx = -gx;
            if (gy < 0) gy = -gy;
            int32_t mag = (gx + gy) >> 2;
            if (mag > 255) mag = 255;
            out[x] = (uint8_t)mag;
            if (mag > 100) edge_cnt++;
        }
    }

    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();
    /* 512×512 方块四条边各 2 像素宽 ≈ 4096 边缘像素 */
    int ok = (edge_cnt >= 3900u && edge_cnt <= 4300u);
    soc_print_bench("Sobel1MP (2MiB)", 1u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok);
    return ok;
}

/* ---------------- 3. 512x512 栅格地图 A* 最短路径规划 (~3.25 MiB) ---------------- */
#define MAP_W 512
#define MAP_H 512
#define MAP_N (MAP_W * MAP_H)

typedef struct {
    uint32_t f_cost;
    uint32_t idx;
} heap_node_t;

static int run_astar_512(void) {
    uint8_t     *obs    = (uint8_t     *)(uintptr_t)(ARENA_BASE + 0x000000u); /* 256 KB */
    uint32_t    *g_cost = (uint32_t    *)(uintptr_t)(ARENA_BASE + 0x040000u); /* 1.0 MiB */
    int32_t     *parent = (int32_t     *)(uintptr_t)(ARENA_BASE + 0x140000u); /* 1.0 MiB */
    heap_node_t *heap   = (heap_node_t *)(uintptr_t)(ARENA_BASE + 0x240000u); /* 1.0 MiB (131072 nodes) */

    /* 构造 512×512 带多道错开隔墙的障碍地图 */
    for (uint32_t i = 0; i < MAP_N; i++) {
        obs[i] = 0u;
        g_cost[i] = 0xFFFFFFFFu;
        parent[i] = -1;
    }
    for (int y = 0; y < MAP_H; y++) {
        if (y < 420) obs[y * MAP_W + 128] = 1u;
        if (y > 90)  obs[y * MAP_W + 256] = 1u;
        if (y < 420) obs[y * MAP_W + 384] = 1u;
    }

    const int sx = 1, sy = 1, gx = 510, gy = 510;
    const uint32_t start_idx = (uint32_t)(sy * MAP_W + sx);
    const uint32_t goal_idx  = (uint32_t)(gy * MAP_W + gx);
    const int dx[4] = { 1, -1, 0, 0 };
    const int dy[4] = { 0, 0, 1, -1 };

    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();

    uint32_t hsz = 0u;
    g_cost[start_idx] = 0u;
    heap[hsz].f_cost = (uint32_t)((gx - sx) + (gy - sy));
    heap[hsz].idx    = start_idx;
    hsz++;

    int found = 0;
    while (hsz > 0u) {
        /* 弹出最小 f_cost 节点 */
        heap_node_t cur = heap[0];
        hsz--;
        if (hsz > 0u) {
            heap[0] = heap[hsz];
            uint32_t p = 0u;
            while (1) {
                uint32_t l = (p << 1) + 1u, r = l + 1u, sm = p;
                if (l < hsz && heap[l].f_cost < heap[sm].f_cost) sm = l;
                if (r < hsz && heap[r].f_cost < heap[sm].f_cost) sm = r;
                if (sm == p) break;
                heap_node_t tmp = heap[p]; heap[p] = heap[sm]; heap[sm] = tmp;
                p = sm;
            }
        }
        uint32_t u = cur.idx;
        if (u == goal_idx) { found = 1; break; }
        uint32_t ug = g_cost[u];
        int ux = (int)(u & (MAP_W - 1u));
        int uy = (int)(u >> 9);

        for (int d = 0; d < 4; d++) {
            int nx = ux + dx[d], ny = uy + dy[d];
            if ((uint32_t)nx >= MAP_W || (uint32_t)ny >= MAP_H) continue;
            uint32_t v = (uint32_t)((ny << 9) | nx);
            if (obs[v]) continue;
            uint32_t ng = ug + 1u;
            if (ng < g_cost[v]) {
                g_cost[v] = ng;
                parent[v] = (int32_t)u;
                int hx = (nx > gx) ? (nx - gx) : (gx - nx);
                int hy = (ny > gy) ? (ny - gy) : (gy - ny);
                uint32_t nf = ng + (uint32_t)(hx + hy);
                /* 入堆（防越界） */
                if (hsz < 131071u) {
                    uint32_t c = hsz++;
                    heap[c].f_cost = nf;
                    heap[c].idx    = v;
                    while (c > 0u) {
                        uint32_t pr = (c - 1u) >> 1;
                        if (heap[pr].f_cost <= heap[c].f_cost) break;
                        heap_node_t tmp = heap[pr]; heap[pr] = heap[c]; heap[c] = tmp;
                        c = pr;
                    }
                }
            }
        }
    }

    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();

    /* 回溯路径验证合法性 */
    uint32_t steps = 0u;
    if (found) {
        int32_t p = (int32_t)goal_idx;
        while (p != (int32_t)start_idx && p >= 0 && steps < 4096u) {
            if (obs[p]) { found = 0; break; }
            p = parent[p];
            steps++;
        }
        if (p != (int32_t)start_idx) found = 0;
    }
    int ok = (found && steps > 1000u && steps == g_cost[goal_idx]);
    soc_print_bench("A*512x512(3.3M)", 1u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok);
    return ok;
}

/* ---------------- 4. 768K 元素 (6.0 MiB 连续空间) LSD 基数排序 ---------------- */
#define SORT_N (768u * 1024u) /* 786,432 × 4 B = 3.0 MiB，双缓冲共 6.0 MiB */

static int run_radix_sort_6mb(void) {
    uint32_t *a = (uint32_t *)(uintptr_t)(ARENA_BASE + 0x000000u); /* 3.0 MiB */
    uint32_t *b = (uint32_t *)(uintptr_t)(ARENA_BASE + 0x300000u); /* 3.0 MiB */

    uint32_t rng = 0x13579BDFu;
    uint32_t xor_in = 0u;
    for (uint32_t i = 0; i < SORT_N; i++) {
        rng ^= rng << 13;
        rng ^= rng >> 17;
        rng ^= rng << 5;
        a[i] = rng;
        xor_in ^= rng;
    }

    soc_l2_stat_reset();
    uint64_t i0 = soc_minstret(), c0 = soc_mcycle();

    /* 4 趟 8-bit LSD 基数排序 */
    uint32_t cnt[256];
    uint32_t *src = a, *dst = b;
    for (uint32_t pass = 0; pass < 4u; pass++) {
        uint32_t sh = pass * 8u;
        for (int k = 0; k < 256; k++) cnt[k] = 0u;
        for (uint32_t i = 0; i < SORT_N; i++) {
            cnt[(src[i] >> sh) & 0xFFu]++;
        }
        uint32_t sum = 0u;
        for (int k = 0; k < 256; k++) {
            uint32_t c = cnt[k];
            cnt[k] = sum;
            sum += c;
        }
        for (uint32_t i = 0; i < SORT_N; i++) {
            uint32_t v = src[i];
            dst[cnt[(v >> sh) & 0xFFu]++] = v;
        }
        uint32_t *tmp = src; src = dst; dst = tmp;
    }

    uint64_t c1 = soc_mcycle(), i1 = soc_minstret();

    /* 校验单调不减与 XOR 守恒 */
    int ok = 1;
    uint32_t xor_out = src[0];
    for (uint32_t i = 1; i < SORT_N; i++) {
        if (src[i] < src[i - 1]) { ok = 0; break; }
        xor_out ^= src[i];
    }
    if (xor_out != xor_in) ok = 0;
    soc_print_bench("Radix768K(6MiB)", 1u, c1 - c0, i1 - i0, L2_HITS, L2_MISSES, ok);
    return ok;
}

int app_main(void) {
    soc_uart_puts("\n=== [04_BIG_RAM_SUITE] VexRiscv RV32IMAC @ 125 MHz (8 MiB PSRAM) ===\n");
    int ok = 1;
    ok &= run_fft64k();
    ok &= run_sobel_1mp();
    ok &= run_astar_512();
    ok &= run_radix_sort_6mb();
    soc_uart_puts(ok ? "  [04_BIG_RAM_SUITE] ALL 4 BIG-RAM BENCHMARKS PASS\n"
                     : "  [04_BIG_RAM_SUITE] SOME BENCHMARK FAILED\n");
    return ok ? 0 : -1;
}
