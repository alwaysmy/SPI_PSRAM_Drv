# 工具链目录说明（`soc/sdk/toolchain/`）

本目录负责统一管理工具链定位，**不将约 950 MB 的二进制工具链提交进 Git 仓库**，同时支持两种使用方式：

## 方式 A：复用本机已安装工具链（默认，零磁盘冗余）
`toolchain.ps1` 自动按以下优先级查找：
1. `soc/sdk/toolchain/local/riscv-gcc/bin` 与 `soc/sdk/toolchain/local/openocd/`（便携目录）
2. 环境变量 `$env:VEX_RISCV_GCC_BIN`、`$env:VEX_OPENOCD_EXE`
3. 本机默认路径（MounRiver WCH `RISC-V Embedded GCC12`、OpenOCD `0.12.0+`）与系统 `PATH`

兼容的工具链前缀：`riscv-wch-elf-`、`riscv32-unknown-elf-`、`riscv-none-elf-`（需支持 `-march=rv32imac -mabi=ilp32`）。

## 方式 B：离线便携打包（可选）
如需把整个工程拷贝到无网络/新机器一键开发，可将工具链直接放进本目录下的 `local/`（已被 `.gitignore` 忽略）：
```text
soc/sdk/toolchain/
├── toolchain.ps1          # 自动定位脚本（纳入 Git）
├── README.md              # 本说明（纳入 Git）
└── local/                 # 便携二进制（.gitignore 忽略）
    ├── riscv-gcc/bin/     # riscv-*-elf-gcc.exe, gdb.exe, objcopy.exe ...
    └── openocd/           # openocd.exe (0.12.0+)
```
Python 依赖：`pyserial`（用于 `uart_load.py` / `run_board_bench.py`）；Windows 原生 `ftd2xx.dll` 由系统 FTDI 驱动提供，无需额外安装 libusb/Zadig。
