    .section .text.startup, "ax"
    .globl _start
_start:
    /* Linux binfmt_flat passes argc at 0(sp), argv at 4(sp) */
    lw      a0, 0(sp)
    addi    a1, sp, 4
    call    main
    /* exit_group(a0) */
    li      a7, 94
    ecall
1:  j       1b
