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
 * GenPsramVexiiLinux32 : 为 Artix-7 35T + 131.25 MHz PSRAM SoC 生成单发射 Linux-capable VexiiRiscv 核
 *
 * 核心配置：
 *   · 单发射 1-lane（省 LUT，100 MHz 轻松收敛）+ BTB(128) + GShare(1KB) + RAS(4) + 全旁路
 *   · 同步寄存器堆（regFileSync=true, regFileDualPortRam=true）
 *   · RV32IMAC_Zba_Zbb_Zbc_Zbs + Zicntr/Zihpm（无 FPU，节省约 3,500 LUT + 4 DSP）
 *   · 完整 Linux 特权级（param.withLinux()：M/S/U 模式 + Sv32 MMU + sfence.vma + rdtime），
 *     同时兼容 M-mode nommu Linux 直接启动与 S-mode Sv32 MMU Linux (OpenSBI) 启动
 *   · 8 KB 2-way L1 I-Cache（64 sets × 2 ways × 64B）
 *   · 8 KB 2-way Write-Back L1 D-Cache（64 sets × 2 ways × 64B）+ Next-Line 硬件预取
 *   · 独立 32-bit Non-Cacheable IO 总线（ioBusAxi -> PLIC / UART16550A / CLINT / SoC MMIO）
 *   · 官方 RISC-V Debug（EmbeddedRiscvJtag withTap=false，直连 Xilinx BSCANE2 USER4）
 */
object GenPsramVexiiLinux32 {
  def main(args: Array[String]): Unit = {
    val outDir = if (args.nonEmpty) args(0) else "."

    val param = new ParamSimple()
    param.xlen = 32
    param.physicalWidth = 32
    param.resetVector = 0x00000000L

    // 开启 Linux 特权级与 Sv32 MMU（M/S/U + Sv32 + sfence.vma）
    param.withLinux()

    // 单发射 1-lane + 全旁路 + 精简分支预测
    param.decoders = 1
    param.lanes = 1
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
    param.btbSets = 128
    param.gshareBytes = 1024
    param.relaxedBranch = true
    param.relaxedShift = true
    param.relaxedSrc = true
    param.relaxedBtb = true
    param.relaxedBtbHit = true
    param.relaxedMulInputs = true
    param.divRadix = 2
    param.divArea = true

    // ISA: RV32IMAC + Zba/Zbb/Zbc/Zbs + Zicntr/Zihpm（无 FPU）
    param.addISA("m", "a", "c", "zba", "zbb", "zbc", "zbs", "zicntr", "zihpm")
    param.privParam.withRdTime = true
    param.additionalPerformanceCounters = 2

    // L1 I-Cache: 8 KB (64 sets × 2 ways × 64B，满足 Sv32 VIPT sets <= 64 约束)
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

    // RISC-V Debug（直连 BSCANE2 USER4 隧道）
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
      // 4 MiB PLIC: Non-Cacheable IO
      new PmaRegionImpl(
        mapping = SizeMapping(0x0C000000L, 4 MiB),
        isMain = false,
        isExecutable = false,
        transfers = M2sTransfers.all
      ),
      // 4 KB NS16550A UART: Non-Cacheable IO
      new PmaRegionImpl(
        mapping = SizeMapping(0x10000000L, 4 KiB),
        isMain = false,
        isExecutable = false,
        transfers = M2sTransfers.all
      ),
      // 64 KB CLINT: Non-Cacheable IO
      new PmaRegionImpl(
        mapping = SizeMapping(0x11000000L, 64 KiB),
        isMain = false,
        isExecutable = false,
        transfers = M2sTransfers.all
      ),
      // 64 KB SoC MMIO: Non-Cacheable IO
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
        setDefinitionName("VexiiRiscvLinux32Axi4")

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
          // 1. 导出 32-bit iBusAxi（若 FetchL1Axi4 为 64-bit 则轻量窄化，若已为 32-bit 则直连）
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

          if (fetchAxi.config.dataWidth == 32) {
            fetchAxi.r.valid := iBusAxi.r.valid
            iBusAxi.r.ready  := fetchAxi.r.ready
            fetchAxi.r.data  := iBusAxi.r.data
            fetchAxi.r.id    := iBusAxi.r.id
            fetchAxi.r.last  := iBusAxi.r.last
            fetchAxi.r.resp  := iBusAxi.r.resp
          } else {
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
          }
          Axi4SpecRenamer(iBusAxi)

          // 2. 导出 32-bit LsuL1Axi4 为 dBusAxi（Write-Back 64B 突发）
          val lsuL1Axi = core.host[LsuL1Axi4Plugin].logic.axi
          val dBusAxi = master(lsuL1Axi.toFullConfig()).setName("dBusAxi")
          Axi4SpecRenamer(dBusAxi)

          // 3. 导出 32-bit Non-Cacheable IO 总线为 ioBusAxi（PLIC / UART16550A / CLINT / MMIO）
          val lsuIoAxi = core.host[LsuCachelessAxi4Plugin].logic.axi
          val ioBusAxi = master(lsuIoAxi.toFullConfig()).setName("ioBusAxi")
          Axi4SpecRenamer(ioBusAxi)

          // 4. 导出 BSCANE2 JTAG 隧道与 ndmreset
          val jtagPlugin = core.host[EmbeddedRiscvJtag]
          val jtagInstruction = slave(cloneOf(jtagPlugin.logic.jtagInstruction)).setName("jtagInstruction")
          jtagPlugin.logic.jtagInstruction <> jtagInstruction
          val ndmreset = out(Bool()).setName("ndmreset")
          ndmreset := jtagPlugin.logic.ndmreset

          // 5. 连接特权级中断（M/S）与 64-bit rdtime
          val privPlugin = core.host[PrivilegedPlugin]
          val rdtime                    = in(UInt(64 bits)).setName("rdtime")
          val timerInterrupt            = in(Bool()).setName("timerInterrupt")
          val softwareInterrupt         = in(Bool()).setName("softwareInterrupt")
          val externalInterrupt         = in(Bool()).setName("externalInterrupt")
          val supervisorExternalInterrupt = in(Bool()).setName("supervisorExternalInterrupt")
          privPlugin.logic.rdtime := rdtime
          privPlugin.logic.harts(0).int.m.timer    := timerInterrupt
          privPlugin.logic.harts(0).int.m.software := softwareInterrupt
          privPlugin.logic.harts(0).int.m.external := externalInterrupt
          privPlugin.logic.harts(0).int.s.external := supervisorExternalInterrupt
        }
      }
    }
  }
}
