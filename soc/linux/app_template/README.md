# VexiiRiscv-Linux32 (nommu / bFLT v4) 用户态 C 交叉编译模板

无需 WSL 或额外下载几百 MB 的 Linux 交叉工具链，直接复用本机已有 `riscv-wch-elf-gcc` (GCC 12) + 纯 Python `elf2flt.py`，即可编译出原生 Linux `bFLT v4` 可执行文件，并通过 `COM17` 一键上传运行。

## 文件说明

| 文件 | 作用 |
| :--- | :--- |
| `main.c` | 示例程序：调用 `getpid`/`uname`/`clock_gettime64` 系统调用，运行 16384 以内素数筛并输出耗时 |
| `linux_syscall.h` | RISC-V Linux 通用 `ecall` 系统调用封装与轻量打印辅助函数 |
| `crt0_bflt.S` | 极简 `bFLT` 入口（从栈取 `argc`/`argv` 调用 `main` 并 `exit_group`） |
| `bflt.ld` | 位置无关扁平链接脚本（`0x40` 起始，`.data` 64 字节对齐） |
| `elf2flt.py` | 纯 Python `ELF32 -> bFLT v4 (FLAT_FLAG_RAM)` 打包脚本 |
| `upload_run_uart.py` | 通过 `COM17` 以 `base64` 分块写入 `/tmp/<app>`、`chmod +x` 并执行 |
| `build_and_run.ps1` | 一键编译、打包并（可选 `-Run`）上传到实板运行的 PowerShell 脚本 |

## 快速使用

```powershell
# 仅编译生成 build\hello.flt
.\soc\linux\app_template\build_and_run.ps1

# 编译 + 通过 COM17 上传到实板 /tmp/hello 并运行
.\soc\linux\app_template\build_and_run.ps1 -Run -Port COM17
```

> **关键编译选项说明**：必须保留 `-mcmodel=medany -fno-jump-tables -msmall-data-limit=0 -Wl,--no-relax`，以禁用 RISC-V 链接器松弛（防止 `auipc` 被松弛为相对 `x0` 的绝对地址访问），保证 100% 位置无关。
>
> 如需完整标准 C 库（`libc` / `pthread` / 动态 ELF），可在 Linux/Docker 环境下使用 `riscv32-buildroot-linux-uclibc-gcc`（nommu）或 `riscv32-linux-musl-gcc` / `riscv32-linux-gnu-gcc`（Sv32 MMU）。
