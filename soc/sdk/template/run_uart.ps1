param(
    [string]$Port = "COM17",
    [string]$OutName = "app",
    [string]$Addr = "0x80020000"
)
$ErrorActionPreference = "Stop"
$AppDir  = $PSScriptRoot
$SocDir  = (Resolve-Path (Join-Path $AppDir "..\..")).Path
$Bin     = Join-Path $AppDir "build\$OutName.bin"
$Loader  = Join-Path $SocDir "tools\uart_load.py"

if (-not (Test-Path $Bin)) {
    & (Join-Path $AppDir "build.ps1") -OutName $OutName
}
python $Loader $Port $Bin --addr $Addr
