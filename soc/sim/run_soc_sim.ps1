$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$WorkDir  = Join-Path $RepoRoot "sim\msim_work\tb_vexriscv_psram_soc"

# 1. 编译最新 BootROM 固件
& (Join-Path $RepoRoot "soc\fw\build_fw.ps1")

if (Test-Path $WorkDir) { Remove-Item -Recurse -Force $WorkDir }
New-Item -ItemType Directory -Path $WorkDir | Out-Null

# 拷贝 BootROM hex 与 VexRiscv RegFile 初始化文件至运行目录
Copy-Item (Join-Path $RepoRoot "soc\fw\build\bootrom.hex") $WorkDir
Copy-Item (Join-Path $RepoRoot "soc\rtl\cpu\VexRiscvPsramAxi4.v_toplevel_RegFilePlugin_regFile.bin") $WorkDir

$Files = @(
    "rtl/common/async_fifo.v",
    "rtl/core/psram_ctrl_core.v",
    "SPI_PSRAM_AXI4/psram_axi4_to_native.v",
    "SPI_PSRAM_AXI4/psram_native_cdc.v",
    "SPI_PSRAM_AXI4/psram_axi4_async_wrap.v",
    "rtl/phy/qspi_io_ddr.v",
    "rtl/phy/psram_phy_ddr.v",
    "sim/model/psram_qspi_model.v",
    "soc/rtl/cpu/VexiiRiscvPsramAxi4.v",
    "soc/rtl/periph/simple_uart_tx.v",
    "soc/rtl/periph/simple_uart_rx.v",
    "soc/rtl/periph/axi4_bootrom.v",
    "soc/rtl/periph/axi4_mmio_regs.v",
    "soc/rtl/periph/axi4_psram_dma.v",
    "soc/rtl/bus/axi4_l2_wb_cache.v",
    "soc/rtl/bus/axi4_psram_arb.v",
    "soc/rtl/bus/rv_axi4_xbar.v",
    "soc/rtl/vexriscv_psram_soc.v",
    "soc/sim/tb_vexriscv_psram_soc.v"
)

Push-Location $WorkDir
try {
    & vlib work | Out-Null
    $absFiles = $Files | ForEach-Object { Join-Path $RepoRoot $_ }
    $vlogOut = & vlog -work work -quiet +define+SIM_BEHAVIORAL @absFiles 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host ($vlogOut -join "`n") -ForegroundColor Red
        exit 1
    }
    $simOut = & vsim -c -work work tb_vexriscv_psram_soc -do "run -all; quit -f" 2>&1
    $text = $simOut -join "`n"
    Write-Host $text
    if ($text -notmatch "VEXRISCV_PSRAM_SOC ALL PASS" -or $text -match "VEXRISCV_PSRAM_SOC FAIL|TIMEOUT") {
        exit 1
    }
} finally {
    Pop-Location
}
