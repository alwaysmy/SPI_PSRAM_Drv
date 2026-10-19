$ErrorActionPreference = 'Stop'
$runTimestamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
$snapshotSource = Join-Path $PSScriptRoot '../sources/rtl/usb/psram_usb_bridge.v'
$testbenchSource = Join-Path $PSScriptRoot 'tb_bridge_20260907_195031.v'
$compiledArtifact = Join-Path $PSScriptRoot "bridge_$runTimestamp.vvp"
$compileLog = Join-Path $PSScriptRoot "compile_$runTimestamp.log"
$simulationLog = Join-Path $PSScriptRoot "simulation_$runTimestamp.log"
Get-FileHash -LiteralPath $snapshotSource,$testbenchSource | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot "inputs_$runTimestamp.json")
& iverilog -g2012 -Wall -s tb_bridge -o $compiledArtifact $testbenchSource $snapshotSource 2>&1 | Tee-Object -FilePath $compileLog
if ($LASTEXITCODE -ne 0) { throw "Compilation failed; this is not DUT defect evidence. Log: $compileLog" }
& vvp $compiledArtifact 2>&1 | Tee-Object -FilePath $simulationLog
if ($LASTEXITCODE -ne 0) { throw "Reproduction failed. Inspect: $simulationLog" }
Write-Output "Simulation evidence: $simulationLog"
