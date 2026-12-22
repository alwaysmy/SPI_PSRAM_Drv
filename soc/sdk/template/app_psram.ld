/* VexRiscv PSRAM 用户应用链接脚本模板（动态加载至 0x8002_0000，无需重编 FPGA 位流）
 * 可用空间：[0x8002_0000, 0x807F_F000) = 8,060 KiB（避开低 128 KB BootROM 运行区与顶 4 KB 保留边界）
 */
ENTRY(_app_start)

MEMORY
{
    PSRAM (rwx) : ORIGIN = 0x80020000, LENGTH = 8060K
}

SECTIONS
{
    .text : {
        KEEP(*(.text.entry))
        *(.text .text.*)
        *(.rodata .rodata.*)
        . = ALIGN(4);
    } > PSRAM

    .data : {
        . = ALIGN(4);
        _sdata = .;
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        _edata = .;
    } > PSRAM

    .bss (NOLOAD) : {
        . = ALIGN(4);
        _sbss = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > PSRAM
}
