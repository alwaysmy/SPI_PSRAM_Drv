$ErrorActionPreference='Stop'
$repositoryRoot=(Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$runStamp=Get-Date -Format yyyyMMdd_HHmmss_fff
$runRoot=Join-Path $PSScriptRoot "run_$runStamp"
$snapshotRoot=Join-Path $runRoot 'sources'
New-Item -ItemType Directory -Path $snapshotRoot -Force | Out-Null
$relativeSources=@('rtl/intf/psram_selftest_top.v','rtl/intf/psram_top.v','rtl/usb/psram_usb_bridge.v','rtl/core/psram_ctrl_core.v','rtl/phy/psram_phy_ef.v','rtl/phy/qspi_engine_ef.v','rtl/phy/qspi_io.v','SPI_PSRAM_NativePort/psram_native_wrap.v','sim/model/psram_qspi_model.v','sim/tb/tb_l4_top.v')
foreach($relativeSource in $relativeSources){
  $destinationPath=Join-Path $snapshotRoot $relativeSource
  New-Item -ItemType Directory -Path (Split-Path $destinationPath) -Force | Out-Null
  Copy-Item -LiteralPath (Join-Path $repositoryRoot $relativeSource) -Destination $destinationPath
}
Get-ChildItem $snapshotRoot -File -Recurse | Get-FileHash | ConvertTo-Json | Set-Content (Join-Path $runRoot "inputs_$runStamp.json")
$commonSources=@('rtl/core/psram_ctrl_core.v','rtl/phy/psram_phy_ef.v','rtl/phy/qspi_engine_ef.v','rtl/phy/qspi_io.v','SPI_PSRAM_NativePort/psram_native_wrap.v','sim/model/psram_qspi_model.v') | ForEach-Object {Join-Path $snapshotRoot $_}
$cases=@(
  @{Name='selftest';Top='tb_selftest';Files=@((Join-Path $snapshotRoot 'rtl/intf/psram_selftest_top.v'),(Join-Path $PSScriptRoot 'functional_primitives_20260907_200315.v'),(Join-Path $PSScriptRoot 'tb_selftest_20260907_200315.v'));Marker='SELFTEST_REGRESSION_PASS'},
  @{Name='top_usb';Top='tb_top_usb';Files=@((Join-Path $snapshotRoot 'rtl/intf/psram_top.v'),(Join-Path $snapshotRoot 'rtl/usb/psram_usb_bridge.v'),(Join-Path $PSScriptRoot 'tb_top_usb_20260907_200315.v'));Marker='TOP_USB_REGRESSION_PASS'},
  @{Name='l4';Top='tb_l4_top';Files=@((Join-Path $snapshotRoot 'rtl/intf/psram_top.v'),(Join-Path $snapshotRoot 'rtl/usb/psram_usb_bridge.v'),(Join-Path $snapshotRoot 'sim/tb/tb_l4_top.v'));Marker='L4-TOP ALL PASS'}
)
$results=@()
foreach($testCase in $cases){
  $caseRoot=Join-Path $runRoot $testCase.Name
  New-Item -ItemType Directory -Path $caseRoot | Out-Null
  $compiledPath=Join-Path $caseRoot "test_$runStamp.vvp"
  $compileLog=Join-Path $caseRoot "compile_$runStamp.log"
  $simulationLog=Join-Path $caseRoot "simulation_$runStamp.log"
  $allSources=$commonSources+$testCase.Files
  & 'D:/MyPrograms/1_DevTool/0_HardDev/iverilog/bin/iverilog.exe' -g2012 -Wall -DSIM_BEHAVIORAL -DSIM_NO_USB -s $testCase.Top -o $compiledPath @allSources 2>&1 | Tee-Object $compileLog
  $compileExit=$LASTEXITCODE
  if($compileExit -ne 0){throw "Compile failed: $($testCase.Name)"}
  Push-Location $caseRoot
  try { & 'D:/MyPrograms/1_DevTool/0_HardDev/iverilog/bin/vvp.exe' $compiledPath 2>&1 | Tee-Object $simulationLog; $simulationExit=$LASTEXITCODE } finally {Pop-Location}
  $simulationText=Get-Content $simulationLog -Raw
  $passed=$simulationExit -eq 0 -and $simulationText.Contains($testCase.Marker) -and $simulationText -notmatch 'FAIL|FATAL|TIMEOUT'
  $results+=[pscustomobject]@{Case=$testCase.Name;CompileExit=$compileExit;SimulationExit=$simulationExit;Pass=$passed;Log=$simulationLog}
}
$results | ConvertTo-Json | Tee-Object (Join-Path $runRoot "summary_$runStamp.json")
if($results.Pass -contains $false){throw 'Top regression failed'}
