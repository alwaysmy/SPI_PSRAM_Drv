ENTRY(app_entry)
MEMORY
{
    PSRAM (rwx) : ORIGIN = 0x80020000, LENGTH = 64K
}
SECTIONS
{
    .text : {
        KEEP(*(.text.entry))
        *(.text .text.*)
        *(.rodata .rodata.*)
        *(.data .data.*)
        . = ALIGN(4);
    } > PSRAM
    .bss (NOLOAD) : {
        *(.bss .bss.* COMMON)
    } > PSRAM
}
