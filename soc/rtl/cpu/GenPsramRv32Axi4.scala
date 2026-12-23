package vexriscv.demo

import spinal.core._
import spinal.lib._
import spinal.lib.bus.amba4.axi.{Axi4ReadOnly, Axi4SpecRenamer}
import spinal.lib.cpu.riscv.debug.DebugTransportModuleParameter
import vexriscv.ip.fpu.FpuParameter
import vexriscv.ip.{DataCacheConfig, InstructionCacheConfig}
import vexriscv.plugin._
import vexriscv.{Riscv, VexRiscv, VexRiscvConfig, plugin}

object GenPsramRv32Axi4 {
  def main(args: Array[String]): Unit = {
    val outDir = if (args.nonEmpty) args(0) else "."
    SpinalConfig(
      mode = Verilog,
      targetDirectory = outDir,
      defaultConfigForClockDomains = ClockDomainConfig(
        resetKind = spinal.core.SYNC,
        resetActiveLevel = LOW
      )
    ).generate {
      val debugResetn = Bool().setName("debugResetn")
      val jtagCd = ClockDomain.external("jtag", withReset = false)

      val cpuConfig = VexRiscvConfig(
        plugins = List(
          new IBusCachedPlugin(
            resetVector = 0x00000000L,
            prediction = STATIC,
            compressedGen = true,
            injectorStage = true,
            config = InstructionCacheConfig(
              cacheSize = 16384,
              bytePerLine = 64,
              wayCount = 1,
              addressWidth = 32,
              cpuDataWidth = 32,
              memDataWidth = 32,
              catchIllegalAccess = true,
              catchAccessFault = true,
              asyncTagMemory = false,
              twoCycleRam = true,
              twoCycleCache = true
            )
          ),
          new DBusCachedPlugin(
            config = new DataCacheConfig(
              cacheSize = 16384,
              bytePerLine = 64,
              wayCount = 1,
              addressWidth = 32,
              cpuDataWidth = 32,
              memDataWidth = 32,
              catchAccessError = true,
              catchIllegal = true,
              catchUnaligned = true,
              withLrSc = true,
              withAmo = true
            ),
            memoryTranslatorPortConfig = null
          ),
          new StaticMemoryTranslatorPlugin(
            ioRange = _(31 downto 28) === 0xF
          ),
          new DecoderSimplePlugin(
            catchIllegalInstruction = true
          ),
          new RegFilePlugin(
            regFileReadyKind = plugin.SYNC,
            zeroBoot = true
          ),
          new IntAluPlugin,
          new SrcPlugin(
            separatedAddSub = false,
            executeInsertion = true
          ),
          new FullBarrelShifterPlugin(earlyInjection = true),
          new MulPlugin,
          new DivPlugin,
          new HazardSimplePlugin(
            bypassExecute = true,
            bypassMemory = true,
            bypassWriteBack = true,
            bypassWriteBackBuffer = true,
            pessimisticUseSrc = false,
            pessimisticWriteRegFile = false,
            pessimisticAddressMatch = false
          ),
          new BranchPlugin(
            earlyBranch = false,
            catchAddressMisaligned = true
          ),
          new CsrPlugin(
            config = CsrPluginConfig(
              catchIllegalAccess = false,
              mvendorid = null,
              marchid = null,
              mimpid = null,
              mhartid = BigInt(0),
              misaExtensionsInit = Riscv.misaToInt("imafc"),
              misaAccess = CsrAccess.READ_ONLY,
              mtvecAccess = CsrAccess.READ_WRITE,
              mtvecInit = 0x00000020L,
              mepcAccess = CsrAccess.READ_WRITE,
              mscratchGen = true,
              mcauseAccess = CsrAccess.READ_ONLY,
              mbadaddrAccess = CsrAccess.READ_ONLY,
              mcycleAccess = CsrAccess.READ_ONLY,
              minstretAccess = CsrAccess.READ_ONLY,
              ecallGen = true,
              ebreakGen = true,
              wfiGenAsWait = false,
              ucycleAccess = CsrAccess.NONE,
              uinstretAccess = CsrAccess.NONE,
              withPrivilegedDebug = true,
              debugTriggers = 2
            )
          ),
          new FpuPlugin(
            externalFpu = false,
            simHalt = false,
            p = FpuParameter(
              withDouble = false,
              asyncRegFile = false,
              schedulerM2sPipe = true
            )
          ),
          new EmbeddedRiscvJtag(
            p = DebugTransportModuleParameter(
              addressWidth = 7,
              version = 1,
              idle = 7
            ),
            debugCd = ClockDomain.current.copy(reset = debugResetn),
            jtagCd = jtagCd,
            withTap = false,
            withTunneling = true
          ),
          new YamlPlugin("cpu_psram_rv32imac.yaml")
        )
      )

      val cpu = new VexRiscv(cpuConfig)
      cpu.setDefinitionName("VexRiscvPsramAxi4")
      cpu.rework {
        for (p <- cpuConfig.plugins) p match {
          case p: IBusCachedPlugin =>
            p.iBus.setAsDirectionLess()
            Axi4SpecRenamer(
              master(p.iBus.toAxi4ReadOnly().toFullConfig())
                .setName("iBusAxi")
            )
          case p: DBusCachedPlugin =>
            p.dBus.setAsDirectionLess()
            Axi4SpecRenamer(
              master(p.dBus.toAxi4Shared(stageCmd = false, pendingWritesMax = 7).toAxi4().toFullConfig())
                .setName("dBusAxi")
            )
          case _ =>
        }
      }
      cpu
    }
  }
}

