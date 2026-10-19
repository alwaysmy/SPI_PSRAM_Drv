# Non-destructive Icarus regression. Every invocation gets a fresh timestamped directory.
$ErrorActionPreference = 'Continue'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$iverilogPath = (Get-Command iverilog).Source
$vvpPath = (Get-Command vvp).Source
$runTimestamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
$runDirectory = Join-Path $PSScriptRoot "run_$runTimestamp"
if (Test-Path -LiteralPath $runDirectory) { throw "Run path already exists: $runDirectory" }
New-Item -ItemType Directory -Path $runDirectory | Out-Null
$snapshotDirectory = Join-Path $runDirectory 'sources'
New-Item -ItemType Directory -Path $snapshotDirectory | Out-Null
$testCases = @(
    @{Name='L1'; Top='tb_l1_core'; Define=@(); Pattern='L1 ALL PASS'; Sources=@('sim/tb/tb_l1_core.v','rtl/core/psram_ctrl_core.v','sim/model/psram_txn_agent.v')},
    @{Name='L1_BAD_ID'; Top='tb_l1_core'; Define=@('-DBAD_ID'); Pattern='L1\(BAD_ID\) PASS: init locked'; Sources=@('sim/tb/tb_l1_core.v','rtl/core/psram_ctrl_core.v','sim/model/psram_txn_agent.v')},
    @{Name='L2'; Top='tb_l2_proto'; Define=@(); Pattern='L2 ALL PASS'; Sources=@('sim/tb/tb_l2_proto.v','rtl/core/psram_ctrl_core.v','sim/model/psram_ref_phy.v','sim/model/psram_qspi_model.v')},
    @{Name='L3_NATIVE'; Top='tb_l3_native'; Define=@(); Pattern='L3-NATIVE ALL PASS'; Sources=@('sim/tb/tb_l3_native.v','rtl/core/psram_ctrl_core.v','SPI_PSRAM_NativePort/psram_native_wrap.v','sim/model/psram_txn_agent.v')},
    @{Name='L3_AXI4'; Top='tb_l3_axi4'; Define=@(); Pattern='L3-AXI4 ALL PASS'; Sources=@('sim/tb/tb_l3_axi4.v','rtl/core/psram_ctrl_core.v','SPI_PSRAM_AXI4/psram_axi4_wrap.v','sim/model/psram_txn_agent.v')},
    @{Name='L3_PHY'; Top='tb_l3_phy'; Define=@('-DSIM_BEHAVIORAL'); Pattern='L3-PHY ALL PASS'; Sources=@('sim/tb/tb_l3_phy.v','rtl/core/psram_ctrl_core.v','rtl/phy/psram_phy_ef.v','rtl/phy/qspi_engine_ef.v','rtl/phy/qspi_io.v','sim/model/psram_qspi_model.v')}
)
$allSources = @($testCases.Sources | Sort-Object -Unique)
$sourceManifest = foreach ($relativeSource in $allSources) {
    $sourcePath = Join-Path $projectRoot $relativeSource
    $frozenPath = Join-Path $snapshotDirectory $relativeSource
    New-Item -ItemType Directory -Path (Split-Path $frozenPath) -Force | Out-Null
    Copy-Item -LiteralPath $sourcePath -Destination $frozenPath
    [PSCustomObject]@{Source=$relativeSource; SHA256=(Get-FileHash -LiteralPath $frozenPath -Algorithm SHA256).Hash}
}
$sourceManifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $runDirectory "sources_$runTimestamp.json")
@("iverilog=$iverilogPath","vvp=$vvpPath","runTimestamp=$runTimestamp","projectRoot=$projectRoot") | Set-Content -LiteralPath (Join-Path $runDirectory "environment_$runTimestamp.txt")
$results = @()
foreach ($testCase in $testCases) {
    $caseDirectory = Join-Path $runDirectory $testCase.Name
    New-Item -ItemType Directory -Path $caseDirectory | Out-Null
    $imagePath = Join-Path $caseDirectory "compiled_$runTimestamp.vvp"
    $compileLog = Join-Path $caseDirectory "compile_$runTimestamp.log"
    $runLog = Join-Path $caseDirectory "run_$runTimestamp.log"
    $compileArguments = @('-g2005','-s',$testCase.Top) + $testCase.Define + @('-o',$imagePath) + @($testCase.Sources | ForEach-Object {Join-Path $snapshotDirectory $_})
    $compileArguments | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $caseDirectory "arguments_$runTimestamp.json")
    Push-Location $caseDirectory
    try {
        & $iverilogPath @compileArguments *> $compileLog
        $compileExit = $LASTEXITCODE
        $runExit = $null
        $caseStatus = 'COMPILE_FAIL'
        if ($compileExit -eq 0) {
            & $vvpPath $imagePath *> $runLog
            $runExit = $LASTEXITCODE
            $runText = Get-Content -LiteralPath $runLog -Raw
            $caseStatus = if ($runExit -eq 0 -and $runText -match $testCase.Pattern -and $runText -notmatch '(?im)(\bFAIL\b|\bFATAL\b|^ERROR\b)') { 'PASS' } else { 'RUN_FAIL' }
        }
        $caseResult = [PSCustomObject]@{Case=$testCase.Name; Status=$caseStatus; CompileExit=$compileExit; RunExit=$runExit; CompileLog=$compileLog; RunLog=$runLog}
        $results += $caseResult
        Write-Output "$($testCase.Name): $caseStatus (compile=$compileExit run=$runExit)"
    } finally { Pop-Location }
}
$results | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $runDirectory "summary_$runTimestamp.json")
$results | Format-Table Case,Status,CompileExit,RunExit | Out-String | Set-Content -LiteralPath (Join-Path $runDirectory "summary_$runTimestamp.txt")
Write-Output "EVIDENCE_DIRECTORY=$runDirectory"
if (@($results | Where-Object Status -ne 'PASS').Count -ne 0) { exit 1 }
exit 0
