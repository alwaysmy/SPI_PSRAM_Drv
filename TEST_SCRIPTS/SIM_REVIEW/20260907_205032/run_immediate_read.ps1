$ErrorActionPreference='Stop'
$repo=(Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$stamp=Get-Date -Format yyyyMMdd_HHmmss_fff
$sources=@('rtl/intf/psram_top.v','rtl/usb/psram_usb_bridge.v','rtl/core/psram_ctrl_core.v','rtl/phy/psram_phy_ef.v','rtl/phy/qspi_engine_ef.v','rtl/phy/qspi_io.v','SPI_PSRAM_NativePort/psram_native_wrap.v','sim/model/psram_qspi_model.v') | ForEach-Object {Join-Path $repo $_}
$sources+=Join-Path $PSScriptRoot 'tb_immediate_read.v'
Get-FileHash $sources | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot "inputs_$stamp.json")
$artifact=Join-Path $PSScriptRoot "immediate_$stamp.vvp"
& iverilog -g2012 -Wall -DSIM_BEHAVIORAL -DSIM_NO_USB -s tb_top_usb -o $artifact @sources 2>&1 | Tee-Object (Join-Path $PSScriptRoot "compile_$stamp.log")
if($LASTEXITCODE -ne 0){throw 'Compile failure'}
& vvp $artifact 2>&1 | Tee-Object (Join-Path $PSScriptRoot "simulation_$stamp.log")
[pscustomobject]@{SimulationExit=$LASTEXITCODE} | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot "result_$stamp.json")
