param(
    [string]$Port = "COM17",
    [string]$Opt = "-O2",
    [string]$Arch = "rv32imafc_zba_zbb_zbc_zbs",
    [string]$Abi = "ilp32f",
    [switch]$BuildOnly
)
$ErrorActionPreference = "Stop"
$ExRoot  = $PSScriptRoot
$SdkDir  = (Resolve-Path (Join-Path $ExRoot "..")).Path
$SocDir  = (Resolve-Path (Join-Path $SdkDir "..")).Path
$IncDir  = Join-Path $SdkDir "include"
$TplDir  = Join-Path $SdkDir "template"
$Loader  = Join-Path $SocDir "tools\uart_load.py"

. (Join-Path $SdkDir "toolchain\toolchain.ps1")
$tc = Get-VexToolchain

$suites = @("01_dsp_suite", "02_control_suite", "03_kinematics_suite", "04_big_ram_suite", "05_dma_bench", "06_fma_bench")
foreach ($s in $suites) {
    $dir = Join-Path $ExRoot $s
    $out = Join-Path $dir "build"
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $elf = Join-Path $out "$s.elf"
    $bin = Join-Path $out "$s.bin"

    Write-Host "`n>>> Building $s ($Arch/$Abi $Opt) ..." -ForegroundColor Cyan
    $gccArgs = @(
        "-march=$Arch", "-mabi=$Abi", $Opt, "-g",
        "-ffreestanding", "-nostdlib", "-nostartfiles",
        "-Wall", "-Wextra", "-I$IncDir",
        "-T", (Join-Path $TplDir "app_psram.ld"),
        (Join-Path $TplDir "start.S"),
        (Join-Path $dir "main.c"),
        "-lgcc", "-o", $elf
    )
    & $tc.Gcc @gccArgs
    if ($LASTEXITCODE -ne 0) { throw "Build failed: $s" }
    & $tc.Size $elf
    & $tc.ObjCopy -O binary $elf $bin

    if (-not $BuildOnly) {
        & $tc.Python $Loader $Port $bin --addr 0x80020000 --timeout 60
        if ($LASTEXITCODE -ne 0) { throw "UART run failed: $s" }
    }
}
Write-Host "`n==== ALL SDK EXAMPLES COMPLETED ====" -ForegroundColor Green
