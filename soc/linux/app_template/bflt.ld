OUTPUT_ARCH(riscv)
ENTRY(_start)

SECTIONS
{
    /* bFLT v4 header is 64 bytes (0x40); text starts immediately at 0x40 */
    . = 0x00000040;

    .text : {
        *(.text.startup)
        *(.text .text.*)
        *(.rodata .rodata.*)
        . = ALIGN(64);
    }

    __data_start = .;
    .data : {
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
    }
    __data_end = .;

    .bss : {
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
    }
    __bss_end = .;

    /DISCARD/ : {
        *(.comment)
        *(.eh_frame*)
        *(.riscv.attributes)
        *(.note*)
    }
}
