#!/bin/bash
#=================================================================================================
# run_xsim_all.sh —— 全量回归 @ Vivado xsim（官方验证载具，2026-09-06）
# 用法（Git Bash，项目根）:  bash sim/scripts/run_xsim_all.sh [speed_part]
# 每级 TB：xvlog 编译 -> xelab 精化 -> xsim -R 运行，日志与快照留存 sim/xsim_out/<TB>/
#=================================================================================================
set -u
VIV=/c/Xilinx/Vivado/2023.1/bin
PRJ=$(cd "$(dirname "$0")/../.." && pwd)
OUT=$PRJ/sim/xsim_out
mkdir -p $OUT

declare -A RES

run_tb() {
    local NAME=$1; shift
    local TOP=$1; shift
    local XDIR=$OUT/$NAME
    rm -rf $XDIR; mkdir -p $XDIR
    cd $XDIR

    # ---- 编译（SIM_BEHAVIORAL 由调用方以 DEFINES 传入）----
    if [ -n "${DEFINES:-}" ]; then
        $VIV/xvlog.bat -work work $DEFINES "$@" > compile.log 2>&1
    else
        $VIV/xvlog.bat -work work "$@" > compile.log 2>&1
    fi
    if grep -qE "ERROR" compile.log; then
        echo "[FAIL-ELAB] $NAME (compile)"; grep -m3 "ERROR" compile.log; RES[$NAME]="COMPILE_ERR"; cd $OUT; return
    fi

    # ---- 精化 ----
    local EXTRA=()
    set +u
    if [ -n "${GENERIC:-}" ]; then
        IFS=';' read -ra GA <<< "$GENERIC"
        for g in "${GA[@]}"; do EXTRA+=(-generic_top "$g"); done
    fi
    $VIV/xelab.bat -relax -s snap ${EXTRA[@]+"${EXTRA[@]}"} $TOP > elab.log 2>&1
    set -u
    if grep -qE "^ERROR" elab.log; then
        echo "[FAIL-ELAB] $NAME (elaborate)"; grep -m3 "ERROR" elab.log; RES[$NAME]="ELAB_ERR"; cd $OUT; return
    fi

    # ---- 运行 ----
    $VIV/xsim.bat snap -R ${PLUSARGS:-} > run.log 2>&1
    if grep -qE "ALL PASS|PASS:.*init locked" run.log && ! grep -qE "FAIL:" run.log; then
        echo "[PASS] $NAME"; RES[$NAME]="PASS"
    else
        echo "[FAIL] $NAME"; grep -E "FAIL|ERROR" run.log | head -3; RES[$NAME]="RUN_FAIL"
    fi
    cd $OUT
}

C=$PRJ/rtl/core/psram_ctrl_core.v
M=$PRJ/sim/model

echo "==== Vivado xsim 全量回归 ===="

DEFINES=""; PLUSARGS=""
run_tb L1      tb_l1_core  $PRJ/sim/tb/tb_l1_core.v $C $M/psram_txn_agent.v

DEFINES="-d BAD_ID"; PLUSARGS=""
run_tb L1_BAD  tb_l1_core  $PRJ/sim/tb/tb_l1_core.v $C $M/psram_txn_agent.v

DEFINES=""; PLUSARGS=""
run_tb L2      tb_l2_proto $PRJ/sim/tb/tb_l2_proto.v $C $M/psram_ref_phy.v $M/psram_qspi_model.v

DEFINES=""; PLUSARGS=""
run_tb L3N     tb_l3_native $PRJ/sim/tb/tb_l3_native.v $PRJ/SPI_PSRAM_NativePort/psram_native_wrap.v $C $M/psram_txn_agent.v

DEFINES=""; PLUSARGS=""
run_tb L3A     tb_l3_axi4  $PRJ/sim/tb/tb_l3_axi4.v $PRJ/SPI_PSRAM_AXI4/psram_axi4_wrap.v $C $M/psram_txn_agent.v

DEFINES="-d SIM_BEHAVIORAL"; PLUSARGS=""
run_tb L3PHY   tb_l3_phy   $PRJ/sim/tb/tb_l3_phy.v $C $PRJ/rtl/phy/psram_phy_ef.v $PRJ/rtl/phy/qspi_engine_ef.v $PRJ/rtl/phy/qspi_io.v $M/psram_qspi_model.v

DEFINES="-d SIM_BEHAVIORAL -d SIM_NO_USB"; PLUSARGS=""
GENERIC=""
run_tb L4TOP   tb_l4_top   $PRJ/sim/tb/tb_l4_top.v $PRJ/rtl/intf/psram_top.v $PRJ/rtl/usb/psram_usb_bridge.v $PRJ/SPI_PSRAM_NativePort/psram_native_wrap.v $C $PRJ/rtl/phy/psram_phy_ef.v $PRJ/rtl/phy/qspi_engine_ef.v $PRJ/rtl/phy/qspi_io.v $M/psram_qspi_model.v

echo "==== 汇总 ===="
PASSN=0; TOTAL=0
for k in L1 L1_BAD L2 L3N L3A L3PHY L4TOP; do
    echo "$k : ${RES[$k]:-SKIP}"; TOTAL=$((TOTAL+1))
    [ "${RES[$k]:-}" = "PASS" ] && PASSN=$((PASSN+1))
done
echo "==== $PASSN/$TOTAL PASS ===="
[ $PASSN -eq $TOTAL ]
