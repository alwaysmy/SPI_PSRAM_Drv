ENTRY(_start)

MEMORY
{
    ROM   (rx)  : ORIGIN = 0x00000000, LENGTH = 32K
    PSRAM (rwx) : ORIGIN = 0x80000000, LENGTH = 8188K
}

SECTIONS
{
    /* BootROM 引导与主程序（不把 CoreMark/Dhrystone 放进 ROM 执行，它们全部搬运到 PSRAM 运行） */
    .text : {
        KEEP(*(.text.init))
        *(EXCLUDE_FILE(*core_list_join.o *core_main.o *core_matrix.o *core_state.o *core_util.o *core_portme.o *dhrystone.o *dhrystone_main.o) .text .text.*)
        *(EXCLUDE_FILE(*core_list_join.o *core_main.o *core_matrix.o *core_state.o *core_util.o *core_portme.o *dhrystone.o *dhrystone_main.o) .rodata .rodata.* .srodata .srodata.*)
        . = ALIGN(4);
    } > ROM

    /* T4 PSRAM 取指测试小段（位于低 64 KB 内，兼容 ModelSim 64 KB 模型） */
    .psram_code 0x80008100 : {
        . = ALIGN(4);
        _spsram_code = .;
        *(.psram_text .psram_text.*)
        . = ALIGN(4);
        _epsram_code = .;
    } > PSRAM AT > ROM
    _sipsram_code = LOADADDR(.psram_code);

    /* CoreMark + Dhrystone 基准代码与只读常量：按需搬运至 PSRAM 0x80010000 执行 */
    .bench_code 0x80010000 : {
        . = ALIGN(4);
        _sbench_code = .;
        *core_list_join.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *core_main.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *core_matrix.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *core_state.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *core_util.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *core_portme.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *dhrystone.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        *dhrystone_main.o(.text .text.* .rodata .rodata.* .srodata .srodata.*)
        . = ALIGN(4);
        _ebench_code = .;
    } > PSRAM AT > ROM
    _sibench_code = LOADADDR(.bench_code);

    /* 已初始化数据放 PSRAM 低区（0x80000000 起） */
    .data 0x80000000 : {
        . = ALIGN(4);
        _sdata = .;
        *(.data .data.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        _edata = .;
    } > PSRAM AT > ROM
    _sidata = LOADADDR(.data);

    /* 未初始化数据（含 Dhrystone 10KB Arr_2_Glob，位于 0x80000000..0x80003FFF） */
    .bss (NOLOAD) : {
        . = ALIGN(4);
        _sbss = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        *(COMMON)
        . = ALIGN(4);
        _ebss = .;
    } > PSRAM

    /* 栈区：[0x80009000, 0x8000F800) = 26 KB（保留在低 64 KB 以兼容 ModelSim） */
    _stack_top = 0x8000F800;
}

