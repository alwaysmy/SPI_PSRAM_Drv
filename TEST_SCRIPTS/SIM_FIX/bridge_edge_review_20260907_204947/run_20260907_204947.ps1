$ErrorActionPreference='Stop'
$stamp=Get-Date -Format yyyyMMdd_HHmmss_fff
$rtl=Join-Path $PSScriptRoot psram_usb_bridge_snapshot_20260907_204947.v
$tb=Join-Path $PSScriptRoot tb_edge_20260907_204947.v
$artifact=Join-Path $PSScriptRoot "edge_$stamp.vvp"
Get-FileHash $rtl,$tb | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot "hashes_$stamp.json")
& iverilog -g2012 -Wall -s tb_bridge -o $artifact $tb $rtl 2>&1 | Tee-Object (Join-Path $PSScriptRoot "compile_$stamp.log")
if($LASTEXITCODE -ne 0){throw 'Compile failed'}
& vvp $artifact 2>&1 | Tee-Object (Join-Path $PSScriptRoot "simulation_$stamp.log")
if($LASTEXITCODE -ne 0){throw 'Simulation failed'}
