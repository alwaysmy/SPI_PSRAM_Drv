ENTRY(_start)

MEMORY
{
    ROM   (rx)  : ORIGIN = 0x00000000, LENGTH = 16K
    PSRAM (rwx) : ORIGIN = 0x80000000, LENGTH = 60K
}

SECTIONS
{
    .text : {
        KEEP(*(.text.init))
        *(.text .text.*)
        *(.rodata .rodata.*)
        . = ALIGN(4);
    } > ROM

    .psram_code 0x80008000 : {
        . = ALIGN(4);
        _spsram_code = .;
        *(.psram_text .psram_text.*)
        . = ALIGN(4);
        _epsram_code = .;
    } > PSRAM AT > ROM
    _sipsram_code = LOADADDR(.psram_code);

    .data 0x80000000 : {
        . = ALIGN(4);
        _sdata = .;
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        _edata = .;
    } > PSRAM AT > ROM
    _sidata = LOADADDR(.data);

    .bss (NOLOAD) : {
        . = ALIGN(4);
        _sbss = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > PSRAM

    _stack_top = 0x8000F000;
}
