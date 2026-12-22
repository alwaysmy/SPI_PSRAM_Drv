param(
    [string]$Serial = "19E80DA",
    [int]$RbbPort = 9824,
    [string]$OutName = "app",
    [switch]$LaunchGdb
)
$ErrorActionPreference = "Stop"
$AppDir = $PSScriptRoot
$SdkDir = (Resolve-Path (Join-Path $AppDir "..")).Path
$SocDir = (Resolve-Path (Join-Path $SdkDir "..")).Path
. (Join-Path $SdkDir "toolchain\toolchain.ps1")
$tc = Get-VexToolchain

if (-not $tc.OpenOCD) { throw "未找到 OpenOCD，请配置 soc/sdk/toolchain/toolchain.ps1" }

$Elf    = Join-Path $AppDir "build\$OutName.elf"
$RbbPy  = Join-Path $SocDir "tools\ftd2xx_rbb.py"
$OcdCfg = Join-Path $SocDir "tools\openocd_bscane2.cfg"

# 先释放可能占用 19E80DA 的 Vivado hw_server
Get-Process -Name hw_server -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 200

Write-Host "[1/2] Starting FTD2XX MPSSE bridge (SN=$Serial -> 127.0.0.1:$RbbPort)..." -ForegroundColor Cyan
$rbb = Start-Process -FilePath $tc.Python -ArgumentList $RbbPy,"--serial",$Serial,"--port",$RbbPort -PassThru -WindowStyle Minimized
Start-Sleep -Seconds 1

try {
    if ($LaunchGdb) {
        Write-Host "[2/2] Starting OpenOCD (GDB :3333) + launching GDB..." -ForegroundColor Cyan
        $ocd = Start-Process -FilePath $tc.OpenOCD -ArgumentList "-f",$OcdCfg -PassThru
        Start-Sleep -Seconds 2
        try {
            & $tc.Gdb -ex "target extended-remote :3333" $Elf
        } finally {
            if (!$ocd.HasExited) { Stop-Process -Id $ocd.Id -Force -ErrorAction SilentlyContinue }
        }
    } else {
        Write-Host "[2/2] Starting OpenOCD (GDB :3333). Connect with:" -ForegroundColor Cyan
        Write-Host "      $($tc.Gdb) -ex `"target extended-remote :3333`" `"$Elf`"" -ForegroundColor Yellow
        & $tc.OpenOCD -f $OcdCfg
    }
} finally {
    if (!$rbb.HasExited) { Stop-Process -Id $rbb.Id -Force -ErrorAction SilentlyContinue }
}
