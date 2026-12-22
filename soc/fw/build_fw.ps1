$ErrorActionPreference = "Stop"
$FwDir = $PSScriptRoot
$OutDir = Join-Path $FwDir "build"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$GccBin = "C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC12\bin"
$Gcc    = Join-Path $GccBin "riscv-wch-elf-gcc.exe"
$ObjCpy = Join-Path $GccBin "riscv-wch-elf-objcopy.exe"
$ObjDmp = Join-Path $GccBin "riscv-wch-elf-objdump.exe"

$Elf = Join-Path $OutDir "bootrom.elf"
$Bin = Join-Path $OutDir "bootrom.bin"
$Hex = Join-Path $OutDir "bootrom.hex"
$Dis = Join-Path $OutDir "bootrom.dis"

& $Gcc -march=rv32imac -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles `
    -Wall -Wextra `
    -T (Join-Path $FwDir "linker.ld") `
    (Join-Path $FwDir "start.S") `
    (Join-Path $FwDir "main.c") `
    -o $Elf

& $ObjCpy -O binary $Elf $Bin
& $ObjDmp -d -S $Elf | Set-Content -Path $Dis -Encoding UTF8

# 转为 32-bit 小端字每行一个的 Verilog $readmemh 格式
$bytes = [System.IO.File]::ReadAllBytes($Bin)
$words = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $bytes.Length; $i += 4) {
    $b0 = if ($i     -lt $bytes.Length) { $bytes[$i]     } else { 0 }
    $b1 = if (($i+1) -lt $bytes.Length) { $bytes[$i + 1] } else { 0 }
    $b2 = if (($i+2) -lt $bytes.Length) { $bytes[$i + 2] } else { 0 }
    $b3 = if (($i+3) -lt $bytes.Length) { $bytes[$i + 3] } else { 0 }
    $w = [uint32]$b0 -bor ([uint32]$b1 -shl 8) -bor ([uint32]$b2 -shl 16) -bor ([uint32]$b3 -shl 24)
    $words.Add($w.ToString("x8"))
}
[System.IO.File]::WriteAllLines($Hex, $words)
Write-Host ("FW_BUILD_OK: {0} bytes ({1} words) -> {2}" -f $bytes.Length, $words.Count, $Hex) -ForegroundColor Green
