    .section .text.init, "ax"
    .global _start
    .global trap_handler

_start:
    /* 设置陷阱入口 mtvec */
    la   t0, trap_handler
    csrw mtvec, t0

    /* 等待 PSRAM init_done == 1（纯寄存器轮询，不碰内存/栈）*/
    li   t0, 0xF0000010
1:
    lw   t1, 0(t0)
    andi t1, t1, 1
    beqz t1, 1b

    /* 设置栈指针（位于 PSRAM 内） */
    la   sp, _stack_top

    /* 搬运 .data 到 PSRAM */
    la   t0, _sidata
    la   t1, _sdata
    la   t2, _edata
2:
    bgeu t1, t2, 3f
    lw   t3, 0(t0)
    sw   t3, 0(t1)
    addi t0, t0, 4
    addi t1, t1, 4
    j    2b
3:
    /* 清零 .bss */
    la   t1, _sbss
    la   t2, _ebss
4:
    bgeu t1, t2, 5f
    sw   zero, 0(t1)
    addi t1, t1, 4
    j    4b
5:
    call main

6:
    j    6b

    .align 4
trap_handler:
    csrr t0, mcause
    li   t1, 0xDEAD0000
    or   t0, t0, t1
    li   t2, 0xF00000F0
    sw   t0, 0(t2)
7:
    j    7b
