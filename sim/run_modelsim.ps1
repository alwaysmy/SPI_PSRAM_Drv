param(
    [string[]]$Suites = @("all")
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$WorkDir  = Join-Path $RepoRoot "sim\msim_work"

if (Test-Path $WorkDir) { Remove-Item -Recurse -Force $WorkDir }
New-Item -ItemType Directory -Path $WorkDir | Out-Null

$AllTests = @(
    @{
        Name  = "tb_l3_axi4"
        Top   = "tb_l3_axi4"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_AXI4/psram_axi4_to_native.v",
            "SPI_PSRAM_AXI4/psram_axi4_wrap.v",
            "sim/model/psram_txn_agent.v",
            "sim/tb/tb_l3_axi4.v"
        )
        Pass  = "L3-AXI4 ALL PASS"
    },
    @{
        Name  = "tb_l3_axi4_zerostrb"
        Top   = "tb_l3_axi4"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_AXI4/psram_axi4_to_native.v",
            "SPI_PSRAM_AXI4/psram_axi4_wrap.v",
            "sim/model/psram_txn_agent.v",
            "sim/tb/tb_l3_axi4_zerostrb.v"
        )
        Pass  = "L3-AXI4 ALL PASS"
    },
    @{
        Name  = "tb_axi4_p0_regression"
        Top   = "tb_axi4_p0_regression"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_AXI4/psram_axi4_to_native.v",
            "SPI_PSRAM_AXI4/psram_axi4_wrap.v",
            "sim/model/psram_txn_agent.v",
            "sim/tb/tb_axi4_p0_regression.v"
        )
        Pass  = "AXI4 P0 REGRESSION ALL PASS"
    },
    @{
        Name  = "tb_l1_core"
        Top   = "tb_l1_core"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "sim/model/psram_txn_agent.v",
            "sim/tb/tb_l1_core.v"
        )
        Pass  = "ALL PASS"
    },
    @{
        Name  = "tb_usb_bridge_host"
        Top   = "tb_usb_bridge_host"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_NativePort/psram_native_wrap.v",
            "rtl/phy/qspi_io.v",
            "rtl/phy/qspi_engine_ef.v",
            "rtl/phy/psram_phy_ef.v",
            "rtl/usb/psram_usb_bridge.v",
            "sim/model/psram_qspi_model.v",
            "sim/tb/tb_usb_bridge_host.v"
        )
        Pass  = "PASS"
    },
    @{
        Name  = "tb_fast80_cdc"
        Top   = "tb_fast80_cdc"
        Files = @(
            "rtl/common/async_fifo.v",
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_NativePort/psram_native_wrap.v",
            "rtl/phy/qspi_io.v",
            "rtl/phy/psram_phy_stream.v",
            "rtl/usb/psram_usb_bridge.v",
            "sim/model/psram_qspi_model.v",
            "sim/tb/tb_fast80_cdc.v"
        )
        Pass  = "PASS"
    },
    @{
        Name  = "tb_phy_ddr"
        Top   = "tb_phy_ddr"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_NativePort/psram_native_wrap.v",
            "rtl/phy/qspi_io_ddr.v",
            "rtl/phy/psram_phy_ddr.v",
            "rtl/usb/psram_usb_bridge.v",
            "sim/model/psram_qspi_model.v",
            "sim/tb/tb_phy_ddr.v"
        )
        Pass  = "PASS"
    },
    @{
        Name  = "tb_scheme_b_perf"
        Top   = "tb_scheme_b_perf"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_NativePort/psram_native_wrap.v",
            "rtl/phy/qspi_io_ddr.v",
            "rtl/phy/psram_phy_ddr.v",
            "rtl/usb/psram_usb_bridge.v",
            "sim/model/psram_qspi_model.v",
            "sim/tb/tb_scheme_b_perf.v"
        )
        Pass  = "SCHEME_B_PERF ALL PASS"
    },
    @{
        Name  = "tb_axi4_b256_perf"
        Top   = "tb_axi4_b256_perf"
        Files = @(
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_AXI4/psram_axi4_to_native.v",
            "SPI_PSRAM_AXI4/psram_axi4_wrap.v",
            "rtl/phy/qspi_io_ddr.v",
            "rtl/phy/psram_phy_ddr.v",
            "sim/model/psram_qspi_model.v",
            "sim/tb/tb_axi4_b256_perf.v"
        )
        Pass  = "AXI4_B256_PERF ALL PASS"
    },
    @{
        Name  = "tb_axi4_native_cdc"
        Top   = "tb_axi4_native_cdc"
        Files = @(
            "rtl/common/async_fifo.v",
            "rtl/core/psram_ctrl_core.v",
            "SPI_PSRAM_AXI4/psram_axi4_to_native.v",
            "SPI_PSRAM_AXI4/psram_native_cdc.v",
            "SPI_PSRAM_AXI4/psram_axi4_async_wrap.v",
            "rtl/phy/qspi_io_ddr.v",
            "rtl/phy/psram_phy_ddr.v",
            "sim/model/psram_qspi_model.v",
            "sim/tb/tb_axi4_native_cdc.v"
        )
        Pass  = "AXI4_NATIVE_CDC ALL PASS"
    }
)

$Selected = if ($Suites -contains "all") { $AllTests } else { $AllTests | Where-Object { $Suites -contains $_.Name } }
$Failed = @()

foreach ($t in $Selected) {
    $runDir = Join-Path $WorkDir $t.Name
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    Write-Host "=== [ModelSim] $($t.Name) ===" -ForegroundColor Cyan
    Push-Location $runDir
    try {
        & vlib work | Out-Null
        $absFiles = $t.Files | ForEach-Object { Join-Path $RepoRoot $_ }
        $vlogOut = & vlog -work work -quiet +define+SIM_BEHAVIORAL @absFiles 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host ($vlogOut -join "`n") -ForegroundColor Red
            $Failed += "$($t.Name) (compile)"
            continue
        }
        $simOut = & vsim -c -work work $t.Top -do "run -all; quit -f" 2>&1
        $text = $simOut -join "`n"
        $hasFail = ($text -match "(?im)(^\s*#?\s*(\*\*\s*Error|Error:|FAIL|FATAL|TIMEOUT|ERR\s))") -or ($text -match "# Errors:\s*[1-9]")
        $hasPass = ($text -match $t.Pass)
        if ($LASTEXITCODE -ne 0 -or $hasFail -or -not $hasPass) {
            Write-Host $text -ForegroundColor Red
            $Failed += "$($t.Name) (sim)"
        } else {
            $summary = ($simOut | Select-String -Pattern "PASS|====|ALL" | ForEach-Object { $_.Line }) -join "`n"
            Write-Host $summary -ForegroundColor Green
        }
    } finally {
        Pop-Location
    }
}

if ($Failed.Count -gt 0) {
    Write-Host "`nMODELSIM REGRESSION FAILED: $($Failed -join ', ')" -ForegroundColor Red
    exit 1
} else {
    Write-Host "`nMODELSIM REGRESSION ALL PASS ($($Selected.Count) suites)" -ForegroundColor Green
    exit 0
}
