$ErrorActionPreference='Stop'
$runStamp=Get-Date -Format 'yyyyMMdd_HHmmss_fff'
$sourceRoot=Join-Path (Split-Path $PSScriptRoot -Parent) 'sources'
$compiledPath=Join-Path $PSScriptRoot ('selftest_' + $runStamp + '.vvp')
$sourceFiles=@(
 (Join-Path $PSScriptRoot 'functional_primitives_20260907_194905.v'),
 (Join-Path $PSScriptRoot 'tb_selftest_connectivity_20260907_194905.v'),
 (Join-Path $sourceRoot 'rtl/intf/psram_selftest_top.v'),
 (Join-Path $sourceRoot 'SPI_PSRAM_NativePort/psram_native_wrap.v'),
 (Join-Path $sourceRoot 'rtl/core/psram_ctrl_core.v'),
 (Join-Path $sourceRoot 'rtl/phy/psram_phy_ef.v'),
 (Join-Path $sourceRoot 'rtl/phy/qspi_engine_ef.v'),
 (Join-Path $sourceRoot 'rtl/phy/qspi_io.v'),
 (Join-Path $sourceRoot 'sim/model/psram_qspi_model.v')
)
& iverilog -g2012 -Wall -DSIM_BEHAVIORAL -s tb_selftest_connectivity -o $compiledPath @sourceFiles 2>&1 | Tee-Object -FilePath (Join-Path $PSScriptRoot ('compile_' + $runStamp + '.log'))
$compileExit=$LASTEXITCODE
if($compileExit -ne 0){throw "Compile failed: $compileExit"}
& vvp $compiledPath 2>&1 | Tee-Object -FilePath (Join-Path $PSScriptRoot ('run_' + $runStamp + '.log'))
$simulationExit=$LASTEXITCODE
[pscustomobject]@{CompileExit=$compileExit;SimulationExit=$simulationExit;ExpectedReproductionExit=1;Note='Read run log: only REPRODUCED_SELFTEST_DISCONNECTED establishes reproduction; other failures do not.'} | ConvertTo-Json | Tee-Object -FilePath (Join-Path $PSScriptRoot ('result_' + $runStamp + '.json'))
