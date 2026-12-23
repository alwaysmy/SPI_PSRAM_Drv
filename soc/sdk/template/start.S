/* 极简 PSRAM 应用入口：清零 .bss -> 调用 app_main() -> 安全返回 BootROM 菜单
 * 沿用 BootROM 栈指针 sp，也可按需在 app_main 内切换至 PSRAM 高地址独立栈。
 */
    .section .text.entry, "ax"
    .global _app_start

_app_start:
    addi sp, sp, -16
    sw   ra, 12(sp)

    /* 开启硬件 FPU (mstatus.FS = 01 Initial，无 FPU 核上 WARL 安全忽略) */
    li   t0, 0x2000
    csrs mstatus, t0

    /* 清零应用自己的 .bss */
    la   t0, _sbss
    la   t1, _ebss
1:
    bgeu t0, t1, 2f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    1b
2:
    call app_main

    lw   ra, 12(sp)
    addi sp, sp, 16
    ret
