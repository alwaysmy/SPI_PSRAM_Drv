$ErrorActionPreference='Stop'
$runTimestamp=Get-Date -Format 'yyyyMMdd_HHmmss_fff'
$projectRoot=(Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$rtlSource=Join-Path $projectRoot 'rtl/usb/psram_usb_bridge.v'
$tbSource=Join-Path $PSScriptRoot 'tb_drain_20260907_201000.v'
$artifact=Join-Path $PSScriptRoot "drain_$runTimestamp.vvp"
Get-FileHash $rtlSource,$tbSource | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot "inputs_$runTimestamp.json")
& iverilog -g2012 -Wall -s tb_bridge -o $artifact $tbSource $rtlSource 2>&1 | Tee-Object (Join-Path $PSScriptRoot "drain_compile_$runTimestamp.log")
if($LASTEXITCODE -ne 0){throw 'Compile failed'}
& vvp $artifact 2>&1 | Tee-Object (Join-Path $PSScriptRoot "drain_simulation_$runTimestamp.log")
if($LASTEXITCODE -ne 0){throw 'Simulation failed'}

