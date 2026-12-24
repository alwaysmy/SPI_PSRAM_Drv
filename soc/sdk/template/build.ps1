param(
    [string]$Opt = "-O2",
    [string]$OutName = "app",
    [string]$Arch = "rv32imafc_zba_zbb_zbc_zbs",
    [string]$Abi = "ilp32f"
)
$ErrorActionPreference = "Stop"
$AppDir = $PSScriptRoot
$SdkDir = (Resolve-Path (Join-Path $AppDir "..")).Path
$IncDir = Join-Path $SdkDir "include"
$OutDir = Join-Path $AppDir "build"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

. (Join-Path $SdkDir "toolchain\toolchain.ps1")
$tc = Get-VexToolchain

$Elf = Join-Path $OutDir "$OutName.elf"
$Bin = Join-Path $OutDir "$OutName.bin"
$Dis = Join-Path $OutDir "$OutName.dis"

$srcFiles = @()
$srcFiles += @(Get-ChildItem $AppDir -Filter "*.S" | ForEach-Object { $_.FullName })
$srcFiles += @(Get-ChildItem $AppDir -Filter "*.c" | ForEach-Object { $_.FullName })

$gccArgs = @(
    "-march=$Arch", "-mabi=$Abi", $Opt, "-g",
    "-ffreestanding", "-nostdlib", "-nostartfiles",
    "-Wall", "-Wextra", "-I$IncDir",
    "-T", (Join-Path $AppDir "app_psram.ld")
) + $srcFiles + @("-lgcc", "-o", $Elf)

& $tc.Gcc @gccArgs
if ($LASTEXITCODE -ne 0) { throw "GCC build failed" }

& $tc.Size $Elf
& $tc.ObjCopy -O binary $Elf $Bin
& $tc.ObjDump -d -S $Elf | Set-Content -Path $Dis -Encoding UTF8

$len = (Get-Item $Bin).Length
Write-Host ("APP_BUILD_OK: {0} bytes -> {1}" -f $len, $Bin) -ForegroundColor Green
