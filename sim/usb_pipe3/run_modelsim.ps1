# run_modelsim.ps1 : PIPE3 VIP-lite 一键编译+仿真（ModelSim SE 2020.4+）
# 用法：pwsh -ExecutionPolicy Bypass -File sim/usb_pipe3/run_modelsim.ps1
# 说明：PIPE3 接口用 SystemVerilog interface，iverilog 不支持；本流程需 ModelSim/Questa/xsim 等
#       支持 SV 的仿真器。输出日志写到 TEST_RESULTS/verify_20261021_pipe3/modelsim/。
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path (Split-Path $here -Parent) -Parent
$logDir = Join-Path $root 'TEST_RESULTS\verify_20261021_pipe3\modelsim'
New-Item -ItemType Directory -Force $logDir | Out-Null

Push-Location $here
try {
    if (-not (Test-Path 'work')) { vlib work | Out-Null }
    $vlog = & vlog -sv +incdir+. pipe3_if.sv pipe3_phy_lite.sv pipe3_link_lite.sv tb_pipe3_lite.sv 2>&1
    $vlog | Tee-Object (Join-Path $logDir 'vlog.log') | Out-Null
    $vlogErr = ($vlog | Select-String -Pattern '\*\* Error' | Measure-Object).Count
    if ($vlogErr -gt 0) {
        $vlog | Write-Output
        Write-Output "PIPE3-LITE: COMPILE_FAIL"
        exit 1
    }
    $vsim = & vsim -c -do "run -all; quit -f" tb_pipe3_lite 2>&1
    $vsim | Tee-Object (Join-Path $logDir 'vsim.log') | Out-Null
    $vsim | Select-String -Pattern 'PIPE3-LITE T|SUMMARY|ALL PASS|FAIL' | ForEach-Object { $_.Line }
    if ($vsim | Select-String -Pattern 'PIPE3-LITE ALL PASS') {
        Write-Output "PIPE3-LITE: PASS"
        exit 0
    } else {
        Write-Output "PIPE3-LITE: FAIL"
        exit 1
    }
} finally {
    Pop-Location
}
