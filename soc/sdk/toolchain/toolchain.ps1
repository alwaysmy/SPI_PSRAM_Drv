#=================================================================================================
# soc/sdk/toolchain/toolchain.ps1 —— VexRiscv PSRAM SoC 工具链自动定位与环境初始化脚本
#
# 查找优先级（高 -> 低）：
#   1. 工程内便携目录：soc/sdk/toolchain/local/riscv-gcc/bin 与 local/openocd/bin（.gitignore 忽略，不膨胀 Git）
#   2. 环境变量：$env:VEX_RISCV_GCC_BIN、$env:VEX_OPENOCD_EXE
#   3. 本机已安装路径（MounRiver WCH GCC12 / OpenOCD 0.12 / 系统 PATH）
#
# 用法（在其他脚本中 dot-source 引入）：
#   . (Join-Path $PSScriptRoot "..\..\toolchain\toolchain.ps1")
#   $tc = Get-VexToolchain
#=================================================================================================

function Get-VexToolchain {
    $TcDir = $PSScriptRoot
    $LocalDir = Join-Path $TcDir "local"

    # 1. 查找 RISC-V GCC 工具链
    $gccCandidates = @(
        (Join-Path $LocalDir "riscv-gcc\bin"),
        $env:VEX_RISCV_GCC_BIN,
        "C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC12\bin"
    )
    $gccPrefix = "riscv-wch-elf-"
    $gccBin = $null
    foreach ($dir in $gccCandidates) {
        if ([string]::IsNullOrWhiteSpace($dir)) { continue }
        foreach ($pfx in @("riscv-wch-elf-", "riscv32-unknown-elf-", "riscv-none-elf-")) {
            $exe = Join-Path $dir ($pfx + "gcc.exe")
            if (Test-Path $exe) {
                $gccBin = $dir
                $gccPrefix = $pfx
                break
            }
        }
        if ($gccBin) { break }
    }
    if (-not $gccBin) {
        foreach ($pfx in @("riscv-wch-elf-", "riscv32-unknown-elf-", "riscv-none-elf-")) {
            $cmd = Get-Command ($pfx + "gcc") -ErrorAction SilentlyContinue
            if ($cmd) {
                $gccBin = Split-Path -Parent $cmd.Source
                $gccPrefix = $pfx
                break
            }
        }
    }
    if (-not $gccBin) {
        throw "未找到 RISC-V GCC 工具链！请设置 `$env:VEX_RISCV_GCC_BIN 或将便携工具链放入 soc/sdk/toolchain/local/riscv-gcc/"
    }

    # 2. 查找 OpenOCD（推荐 0.12.0+ 支持 riscv bscan_tunnel）
    $ocdCandidates = @(
        (Join-Path $LocalDir "openocd\bin\openocd.exe"),
        (Join-Path $LocalDir "openocd\openocd.exe"),
        $env:VEX_OPENOCD_EXE,
        "D:\MyPrograms\1_DevTool\0_HardDev\MCU_Tool\1_MCUprogrammer\openocd-0.12.0+dev-x64-win\openocd.exe"
    )
    $openocd = $null
    foreach ($exe in $ocdCandidates) {
        if (-not [string]::IsNullOrWhiteSpace($exe) -and (Test-Path $exe)) {
            $openocd = $exe
            break
        }
    }
    if (-not $openocd) {
        $cmd = Get-Command "openocd" -ErrorAction SilentlyContinue
        if ($cmd) { $openocd = $cmd.Source }
    }

    # 3. 查找 Python
    $pyCmd = Get-Command "python" -ErrorAction SilentlyContinue
    $python = if ($pyCmd) { $pyCmd.Source } else { "python" }

    return [PSCustomObject]@{
        GccBin   = $gccBin
        Prefix   = $gccPrefix
        Gcc      = Join-Path $gccBin ($gccPrefix + "gcc.exe")
        ObjCopy  = Join-Path $gccBin ($gccPrefix + "objcopy.exe")
        ObjDump  = Join-Path $gccBin ($gccPrefix + "objdump.exe")
        Size     = Join-Path $gccBin ($gccPrefix + "size.exe")
        Gdb      = Join-Path $gccBin ($gccPrefix + "gdb.exe")
        OpenOCD  = $openocd
        Python   = $python
    }
}
