<#
.SYNOPSIS
    通过板载 19E80DA JTAG (OpenOCD) 将 Linux 6.5.12 Image 与 DTB 烧入 PSRAM 并启动，随后自动进入 COM17 交互式串口终端。
.EXAMPLE
    .\soc\linux\scripts\boot_linux_jtag.ps1
    .\soc\linux\scripts\boot_linux_jtag.ps1 -Port COM17 -Verify
#>
param(
    [string]$Port = "COM17",
    [int]$Baud = 115200,
    [string]$SerialSN = "19E80DA",
    [switch]$Verify,
    [switch]$SkipConsole
)

$ErrorActionPreference = "Stop"
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$wtRoot = Resolve-Path (Join-Path $scriptDir "..\..\..")
$dtbOut = Join-Path $wtRoot "build\linux_images\vexii_psram_35t.dtb"
$imgPath = Join-Path $wtRoot "build\linux_images\linux-6.5.12\Image"

if (-not (Test-Path $imgPath)) {
    throw "Linux Image not found: $imgPath`nPlease download linux-6.5.12-rv32nommu-cnl-1.zip into build\linux_images\linux-6.5.12\"
}

Write-Host "[1/2] Generating hardware DTB -> $dtbOut" -ForegroundColor Cyan
python (Join-Path $scriptDir "mkdtb.py") -o $dtbOut

$pyArgs = @(
    (Join-Path $scriptDir "boot_linux_jtag.py"),
    "--serial-sn", $SerialSN,
    "--port", $Port,
    "--baud", "$Baud",
    "--image", $imgPath,
    "--dtb", $dtbOut
)
if ($Verify) {
    $pyArgs += "--verify"
} elseif (-not $SkipConsole) {
    $pyArgs += "--console"
}

Write-Host "[2/2] Loading Linux via JTAG ($SerialSN) & connecting $Port ..." -ForegroundColor Cyan
python @pyArgs
