$ErrorActionPreference = "Stop"
$FwDir   = $PSScriptRoot
$OutDir  = Join-Path $FwDir "build"
$ObjDir  = Join-Path $OutDir "obj"
New-Item -ItemType Directory -Force -Path $ObjDir | Out-Null

$GccBin  = "C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC12\bin"
$Gcc     = Join-Path $GccBin "riscv-wch-elf-gcc.exe"
$ObjCpy  = Join-Path $GccBin "riscv-wch-elf-objcopy.exe"
$ObjDmp  = Join-Path $GccBin "riscv-wch-elf-objdump.exe"
$SizeExe = Join-Path $GccBin "riscv-wch-elf-size.exe"

$Elf = Join-Path $OutDir "bootrom.elf"
$Bin = Join-Path $OutDir "bootrom.bin"
$Hex = Join-Path $OutDir "bootrom.hex"
$Dis = Join-Path $OutDir "bootrom.dis"

$CommonFlags = @("-march=rv32imac", "-mabi=ilp32", "-ffreestanding", "-fno-builtin", "-I$FwDir")

function Compile-Obj([string]$Src, [string]$OutName, [string[]]$ExtraFlags) {
    $obj = Join-Path $ObjDir $OutName
    & $Gcc @CommonFlags @ExtraFlags -c $Src -o $obj
    if ($LASTEXITCODE -ne 0) { throw "Compile failed: $Src" }
    return $obj
}

$Objs = New-Object System.Collections.Generic.List[string]
$Objs.Add((Compile-Obj (Join-Path $FwDir "start.S")      "start.o"      @("-Os")))
$Objs.Add((Compile-Obj (Join-Path $FwDir "main.c")       "main.o"       @("-Os", "-Wall", "-Wextra")))
$Objs.Add((Compile-Obj (Join-Path $FwDir "soc_printf.c") "soc_printf.o" @("-Os", "-Wall", "-Wextra")))

# EEMBC CoreMark 1.0 (-O3 -funroll-loops)
$CmDir   = Join-Path $FwDir "bench\coremark"
$CmFlags = @("-O3", "-funroll-loops", "-I$CmDir", "-Wno-unused-parameter", "-Wno-sign-compare")
$Objs.Add((Compile-Obj (Join-Path $CmDir "core_list_join.c") "core_list_join.o" $CmFlags))
$Objs.Add((Compile-Obj (Join-Path $CmDir "core_matrix.c")    "core_matrix.o"    $CmFlags))
$Objs.Add((Compile-Obj (Join-Path $CmDir "core_state.c")     "core_state.o"     $CmFlags))
$Objs.Add((Compile-Obj (Join-Path $CmDir "core_util.c")      "core_util.o"      $CmFlags))
$Objs.Add((Compile-Obj (Join-Path $CmDir "core_portme.c")    "core_portme.o"    $CmFlags))
$Objs.Add((Compile-Obj (Join-Path $CmDir "core_main.c")      "core_main.o"      ($CmFlags + @("-Dmain=coremark_main"))))

# Dhrystone 2.1 (-O3, 源码内置 #pragma GCC optimize ("no-inline"))
$DhDir   = Join-Path $FwDir "bench\dhrystone"
$DhFlags = @("-O3", "-I$DhDir", "-Wno-implicit-int", "-Wno-implicit-function-declaration", "-Wno-return-type", "-Wno-old-style-definition")
$Objs.Add((Compile-Obj (Join-Path $DhDir "dhrystone.c")      "dhrystone.o"      $DhFlags))
$Objs.Add((Compile-Obj (Join-Path $DhDir "dhrystone_main.c") "dhrystone_main.o" $DhFlags))

& $Gcc -march=rv32imac -mabi=ilp32 -nostdlib -nostartfiles `
    -T (Join-Path $FwDir "linker.ld") `
    @Objs -lgcc -o $Elf
if ($LASTEXITCODE -ne 0) { throw "Link failed" }

& $SizeExe $Elf
& $ObjCpy -O binary $Elf $Bin
& $ObjDmp -d -S $Elf | Set-Content -Path $Dis -Encoding UTF8

# 转为 32-bit 小端字每行一个的 Verilog $readmemh 格式
$bytes = [System.IO.File]::ReadAllBytes($Bin)
if ($bytes.Length -gt 32768) {
    throw "BootROM image overflow: $($bytes.Length) bytes > 32768 bytes!"
}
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

