OUTPUT_ARCH(riscv)
ENTRY(_start)

SECTIONS
{
    . = 0x80080000;

    .text : {
        *(.text.boot)
        *(.text .text.*)
        *(.rodata .rodata.*)
        . = ALIGN(16);
    }

    .data : {
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(16);
    }

    .bss (NOLOAD) : {
        __bss_start = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(16);
        __bss_end = .;
        . = . + 0x4000;
        __stack_top = .;
    }
}
