<#
.SYNOPSIS
    使用本机 RISC-V GCC 交叉编译 Linux nommu (bFLT v4) 用户态 C 程序，并可选通过 COM17 上传运行。
.EXAMPLE
    .\soc\linux\app_template\build_and_run.ps1 -Run -Port COM17
#>
param(
    [string]$AppName = "hello",
    [string]$Port = "COM17",
    [int]$Baud = 115200,
    [switch]$Run
)

$ErrorActionPreference = "Stop"
$AppDir = $PSScriptRoot
$OutDir = Join-Path $AppDir "build"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$GccBin = "C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC12\bin"
$Gcc    = Join-Path $GccBin "riscv-wch-elf-gcc.exe"
if (-not (Test-Path $Gcc)) {
    throw "RISC-V GCC not found at $Gcc"
}

$Elf = Join-Path $OutDir "$AppName.elf"
$Flt = Join-Path $OutDir "$AppName.flt"

$Flags = @(
    "-march=rv32imac", "-mabi=ilp32",
    "-mcmodel=medany", "-fno-jump-tables", "-msmall-data-limit=0",
    "-Wl,--no-relax",
    "-Os", "-Wall", "-Wextra",
    "-ffreestanding", "-nostdlib", "-nostartfiles",
    "-T", (Join-Path $AppDir "bflt.ld")
)

Write-Host "[1/2] Compiling $AppName.elf ..." -ForegroundColor Cyan
& $Gcc @Flags (Join-Path $AppDir "crt0_bflt.S") (Join-Path $AppDir "main.c") -lgcc -o $Elf
if ($LASTEXITCODE -ne 0) { throw "GCC compile failed" }

Write-Host "[2/2] Converting ELF -> bFLT v4 ($AppName.flt) ..." -ForegroundColor Cyan
python (Join-Path $AppDir "elf2flt.py") $Elf $Flt

if ($Run) {
    Write-Host "[3/3] Uploading & running /tmp/$AppName on $Port ..." -ForegroundColor Cyan
    python (Join-Path $AppDir "upload_run_uart.py") --port $Port --baud $Baud --file $Flt --remote "/tmp/$AppName"
}
