# QSPI PSRAM 控制器仿真回归
# 用法（Git Bash / Linux）:
#   make l0        # L0 编译检查（Vivado 2023.1 xvlog）
#   make l1        # L1 核心逻辑级（事务代理）
#   make l1_bad    # L1 init 失败路径（KGD=0x55 -> 锁定）
#   make l2        # L2 协议级（参考PHY + 芯片行为模型）
#   make l3n       # 封装级：native 端口
#   make l3a       # 封装级：AXI4 端口
#   make l3phy     # L3：真 PHY 链（EF 引擎复用）
#   make all
# L3（真 PHY RTL）: 把 rtl/phy/psram_phy.v 加入 l2 的源列表并替换 psram_ref_phy 后复用

IV  := iverilog
VVP := vvp
XVLOG := /c/Xilinx/Vivado/2023.1/bin/xvlog.bat
CORE := rtl/core/psram_ctrl_core.v
ALLSRC := $(CORE) SPI_PSRAM_NativePort/psram_native_wrap.v SPI_PSRAM_AXI4/psram_axi4_wrap.v sim/model/psram_qspi_model.v sim/model/psram_ref_phy.v sim/model/psram_txn_agent.v sim/tb/tb_l1_core.v sim/tb/tb_l2_proto.v sim/tb/tb_l3_native.v sim/tb/tb_l3_axi4.v

.PHONY: all l0 l1 l1_bad l2 l3n l3a l3phy clean

all: l0 l1 l1_bad l2 l3n l3a l3phy

l0:
	$(XVLOG) -quiet $(ALLSRC)

l1:
	$(IV) -g2005 -o sim/out_l1.vvp sim/tb/tb_l1_core.v $(CORE) sim/model/psram_txn_agent.v
	$(VVP) sim/out_l1.vvp

l1_bad:
	$(IV) -g2005 -o sim/out_l1b.vvp sim/tb/tb_l1_core.v $(CORE) sim/model/psram_txn_agent.v
	$(VVP) sim/out_l1b.vvp +BAD_ID=1

l2:
	$(IV) -g2005 -o sim/out_l2.vvp sim/tb/tb_l2_proto.v $(CORE) sim/model/psram_ref_phy.v sim/model/psram_qspi_model.v
	$(VVP) sim/out_l2.vvp

l3n:
	$(IV) -g2005 -o sim/out_l3n.vvp sim/tb/tb_l3_native.v $(CORE) SPI_PSRAM_NativePort/psram_native_wrap.v sim/model/psram_txn_agent.v
	$(VVP) sim/out_l3n.vvp

l3a:
	$(IV) -g2005 -o sim/out_l3a.vvp sim/tb/tb_l3_axi4.v $(CORE) SPI_PSRAM_AXI4/psram_axi4_wrap.v sim/model/psram_txn_agent.v
	$(VVP) sim/out_l3a.vvp

l3phy:
	$(IV) -g2005 -DSIM_BEHAVIORAL -o sim/out_l3p.vvp sim/tb/tb_l3_phy.v $(CORE) rtl/phy/psram_phy_ef.v rtl/phy/qspi_engine_ef.v rtl/phy/qspi_io.v sim/model/psram_qspi_model.v
	$(VVP) sim/out_l3p.vvp

clean:
	rm -f sim/out_*.vvp
