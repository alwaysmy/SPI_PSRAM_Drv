package vexiiriscv

import spinal.core._
import spinal.lib._
import spinal.lib.bus.amba4.axi.{Axi4Config, Axi4ReadOnly, Axi4SpecRenamer}
import spinal.lib.bus.misc.SizeMapping
import spinal.lib.bus.tilelink.M2sTransfers
import spinal.lib.system.tag.{PmaRegion, PmaRegionImpl}
import vexiiriscv.execute.lsu.{LsuCachelessAxi4Plugin, LsuL1Axi4Plugin}
import vexiiriscv.fetch.FetchL1Axi4Plugin
import vexiiriscv.misc.{EmbeddedRiscvJtag, PrivilegedPlugin}

/**
 * GenPsramVexiiAxi4 : 为 Artix-7 35T + 131.25 MHz PSRAM SoC 生成双发射 VexiiRiscv 核
 *
 * 核心配置：
 *   · 2-lane 双发射（关 Late-ALU 压 35T 面积）+ BTB(256) + GShare(2KB) + RAS(4) + 全旁路 (allowBypassFrom=0)
 *   · 同步寄存器堆（regFileSync=true, regFileDualPortRam=true）：拆拍切断 Dispatch->RF->Bypass 关键路径以收敛 100 MHz
 *   · RV32IMAFC_Zba_Zbb_Zbc_Zbs（单精度全精度真 IEEE-754 FMA，复用整数乘法器 DSP48）
 *   · 8 KB 2-way L1 I-Cache（64-bit 内部取指 -> 32-bit iBusAxi）
 *   · 8 KB 2-way Write-Back L1 D-Cache + Next-Line 硬件预取（32-bit dBusAxi）
 *   · 独立 32-bit Non-Cacheable IO 总线（ioBusAxi，直连片上 MMIO）
 *   · 官方 RISC-V Debug（EmbeddedRiscvJtag withTap=false，直连 Xilinx BSCANE2 USER4）
 */
object GenPsramVexiiAxi4 {
  def main(args: Array[String]): Unit = {
    val outDir = if (args.nonEmpty) args(0) else "."

    val param = new ParamSimple()
    param.xlen = 32
    param.physicalWidth = 32
    param.resetVector = 0x00000000L

    // 双发射 2-lane + 全旁路 + 分支预测（regFileSync=true 拆拍收敛 100MHz + 关 Late-ALU 控 35T 面积）
    param.decoders = 2
    param.lanes = 2
    param.regFileSync = true
    param.regFileDualPortRam = true
    param.regFileRegBasedRam = false
    param.withLateAlu = false
    param.storeRs2Late = false
    param.withAlignerBuffer = true
    param.withDispatcherBuffer = true
    param.allowBypassFrom = 0
    param.withBtb = true
    param.withGShare = true
    param.withRas = true
    param.btbSets = 256
    param.gshareBytes = 2048
    param.relaxedBranch = true
    param.relaxedShift = true
    param.relaxedSrc = true
    param.relaxedBtb = true
    param.relaxedBtbHit = true
    param.relaxedMulInputs = true
    param.divRadix = 2
    param.divArea = true

    // ISA: RV32IMAFC + Zba/Zbb/Zbc/Zbs + Zicntr/Zihpm（单精度全精度真 FMA）
    param.addISA("m", "a", "f", "c", "zba", "zbb", "zbc", "zbs", "zihpm")
    param.fpuMulParam.withFma = true
    param.fpuMulParam.fmaFullAccuracy = true
    param.fpuIgnoreSubnormal = false
    param.additionalPerformanceCounters = 2

    // L1 I-Cache: 8 KB (64 sets × 2 ways × 64B，配合片上 64 KB L2)，64-bit -> 32-bit iBusAxi
    param.fetchL1Enable = true
    param.fetchL1Sets = 64
    param.fetchL1Ways = 2
    param.fetchL1RefillCount = 1
    param.fetchBus = FetchBusEnum.axi4
    param.fetchMemDataWidthMin = 32

    // L1 D-Cache: 8 KB Write-Back (64 sets × 2 ways × 64B) + Next-Line 硬件预取
    param.lsuL1Enable = true
    param.lsuL1Sets = 64
    param.lsuL1Ways = 2
    param.lsuL1RefillCount = 1
    param.lsuL1WritebackCount = 1
    param.lsuStoreBufferSlots = 2
    param.lsuStoreBufferOps = 4
    param.withLsuBypass = true
    param.lsuHardwarePrefetch = "nl"
    param.lsuL1Bus = LsuL1BusEnum.axi4
    param.lsuBus = LsuBusEnum.axi4
    param.lsuMemDataWidthMin = 32

    // RISC-V Debug（与现有 BSCANE2 USER4 隧道无缝兼容）
    param.privParam.withDebug = true
    param.privParam.debugTriggers = 2
    param.embeddedJtagInstruction = true
    param.embeddedJtagTap = false
    param.bootMemClear = false

    param.fixIsaParams()

    val regions = Seq[PmaRegion](
      // 32 KB BootROM: Cacheable + Executable
      new PmaRegionImpl(
        mapping = SizeMapping(0x00000000L, 32 KiB),
        isMain = true,
        isExecutable = true,
        transfers = M2sTransfers.all
      ),
      // 8 MiB PSRAM: Cacheable + Executable
      new PmaRegionImpl(
        mapping = SizeMapping(0x80000000L, 8 MiB),
        isMain = true,
        isExecutable = true,
        transfers = M2sTransfers.all
      ),
      // 64 KB MMIO: Non-Cacheable IO (直通 ioBusAxi)
      new PmaRegionImpl(
        mapping = SizeMapping(0xF0000000L, 64 KiB),
        isMain = false,
        isExecutable = false,
        transfers = M2sTransfers.all
      )
    )

    SpinalConfig(
      mode = Verilog,
      targetDirectory = outDir,
      defaultConfigForClockDomains = ClockDomainConfig(
        resetKind = spinal.core.SYNC,
        resetActiveLevel = LOW
      )
    ).generate {
      new Component {
        setDefinitionName("VexiiRiscvPsramAxi4")

        val debugResetn = in(Bool()).setName("debugResetn")
        val jtag_clk    = in(Bool()).setName("jtag_clk")

        val plugins = param.plugins()
        plugins.foreach {
          case p: EmbeddedRiscvJtag =>
            p.debugCd = ClockDomain.current.copy(reset = debugResetn)
            p.noTapCd = ClockDomain(jtag_clk)
          case _ =>
        }
        ParamSimple.setPma(plugins, regions)

        val core = VexiiRiscv(plugins)

        val ioBridge = spinal.core.fiber.Fiber build new Area {
          // 1. 将 64-bit 固定 64B-line FetchL1Axi4 轻量窄化为 32-bit iBusAxi（8x64b -> 16x32b INCR）
          val fetchAxi = core.host[FetchL1Axi4Plugin].logic.axi
          val iBusAxi = master(
            Axi4ReadOnly(Axi4Config(addressWidth = 32, dataWidth = 32, idWidth = fetchAxi.config.idWidth))
          ).setName("iBusAxi")
          iBusAxi.ar.valid  := fetchAxi.ar.valid
          fetchAxi.ar.ready := iBusAxi.ar.ready
          iBusAxi.ar.addr   := fetchAxi.ar.addr
          iBusAxi.ar.id     := fetchAxi.ar.id
          iBusAxi.ar.len    := U(15, 8 bits)
          iBusAxi.ar.size   := U(2, 3 bits)
          iBusAxi.ar.burst  := B"01"
          iBusAxi.ar.lock   := B"0"
          iBusAxi.ar.cache  := B"1111"
          iBusAxi.ar.prot   := B"110"
          iBusAxi.ar.qos    := B"0000"
          iBusAxi.ar.region := B"0000"

          val rPhase   = RegInit(False)
          val rLow     = Reg(Bits(32 bits)) init(0)
          val rLowResp = Reg(Bits(2 bits)) init(0)
          when(iBusAxi.r.fire) {
            when(!rPhase) {
              rLow     := iBusAxi.r.data
              rLowResp := iBusAxi.r.resp
              rPhase   := True
            } otherwise {
              rPhase   := False
            }
          }
          iBusAxi.r.ready   := !rPhase || fetchAxi.r.ready
          fetchAxi.r.valid  := rPhase && iBusAxi.r.valid
          fetchAxi.r.data   := iBusAxi.r.data ## rLow
          fetchAxi.r.id     := iBusAxi.r.id
          fetchAxi.r.last   := iBusAxi.r.last
          fetchAxi.r.resp   := (rLowResp =/= 0) ? rLowResp | iBusAxi.r.resp
          Axi4SpecRenamer(iBusAxi)

          // 2. 导出 32-bit LsuL1Axi4 为 dBusAxi（Write-Back 64B 突发）
          val lsuL1Axi = core.host[LsuL1Axi4Plugin].logic.axi
          val dBusAxi = master(lsuL1Axi.toFullConfig()).setName("dBusAxi")
          Axi4SpecRenamer(dBusAxi)

          // 3. 导出 32-bit Non-Cacheable IO 总线为 ioBusAxi（直连片上 MMIO）
          val lsuIoAxi = core.host[LsuCachelessAxi4Plugin].logic.axi
          val ioBusAxi = master(lsuIoAxi.toFullConfig()).setName("ioBusAxi")
          Axi4SpecRenamer(ioBusAxi)

          // 4. 导出 BSCANE2 JTAG 隧道与 ndmreset（与现有顶层命名一致）
          val jtagPlugin = core.host[EmbeddedRiscvJtag]
          val jtagInstruction = slave(cloneOf(jtagPlugin.logic.jtagInstruction)).setName("jtagInstruction")
          jtagPlugin.logic.jtagInstruction <> jtagInstruction
          val ndmreset = out(Bool()).setName("ndmreset")
          ndmreset := jtagPlugin.logic.ndmreset

          // 5. 连接特权级中断与 rdtime
          val privPlugin = core.host[PrivilegedPlugin]
          val timerInterrupt    = in(Bool()).setName("timerInterrupt")
          val softwareInterrupt = in(Bool()).setName("softwareInterrupt")
          val externalInterrupt = in(Bool()).setName("externalInterrupt")
          privPlugin.logic.rdtime := U(0, 64 bits)
          privPlugin.logic.harts(0).int.m.timer    := timerInterrupt
          privPlugin.logic.harts(0).int.m.software := softwareInterrupt
          privPlugin.logic.harts(0).int.m.external := externalInterrupt
        }
      }
    }
  }
}
