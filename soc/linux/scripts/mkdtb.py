#!/usr/bin/env python3
"""
mkdtb.py : 纯 Python 生成 Artix-7 35T VexiiRiscv-Linux32 标准 FDT v17 DTB 二进制
（零外部 dtc 依赖，与 soc/linux/dts/vexii_psram_35t.dts 严格一一对应）
"""
import argparse
import struct
from pathlib import Path

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_END = 9


def align4(b: bytes) -> bytes:
    rem = len(b) & 3
    return b if rem == 0 else b + b"\x00" * (4 - rem)


class FdtBuilder:
    def __init__(self):
        self.struct = bytearray()
        self.strings = bytearray()
        self.str_off = {}

    def _str_offset(self, name: str) -> int:
        if name not in self.str_off:
            self.str_off[name] = len(self.strings)
            self.strings.extend(name.encode("ascii") + b"\x00")
        return self.str_off[name]

    def begin_node(self, name: str):
        self.struct.extend(struct.pack(">I", FDT_BEGIN_NODE))
        self.struct.extend(align4(name.encode("ascii") + b"\x00"))

    def end_node(self):
        self.struct.extend(struct.pack(">I", FDT_END_NODE))

    def prop(self, name: str, val: bytes = b""):
        off = self._str_offset(name)
        self.struct.extend(struct.pack(">III", FDT_PROP, len(val), off))
        self.struct.extend(align4(val))

    def prop_u32(self, name: str, *vals: int):
        self.prop(name, b"".join(struct.pack(">I", v & 0xFFFFFFFF) for v in vals))

    def prop_str(self, name: str, *vals: str):
        self.prop(name, b"".join(v.encode("ascii") + b"\x00" for v in vals))

    def finish(self, rsv_entries=None) -> bytes:
        self.struct.extend(struct.pack(">I", FDT_END))
        header_size = 40
        mem_rsvmap = bytearray()
        for addr, size in (rsv_entries or []):
            mem_rsvmap.extend(struct.pack(">QQ", addr, size))
        mem_rsvmap.extend(b"\x00" * 16)  # terminator (0, 0)
        off_mem_rsvmap = header_size
        off_dt_struct = off_mem_rsvmap + len(mem_rsvmap)
        off_dt_strings = off_dt_struct + len(self.struct)
        total_size = off_dt_strings + len(self.strings)
        hdr = struct.pack(
            ">IIIIIIIIII",
            FDT_MAGIC,
            total_size,
            off_dt_struct,
            off_dt_strings,
            off_mem_rsvmap,
            17,  # version
            16,  # last_comp_version
            0,   # boot_cpuid_phys
            len(self.strings),
            len(self.struct),
        )
        return hdr + bytes(mem_rsvmap) + bytes(self.struct) + bytes(self.strings)


def build_dtb(
    mem_size: int = 0x00800000,
    bootargs: str = "earlycon=uart8250,mmio,0x10000000,115200n8 console=ttyS0,115200n8 rdinit=/bin/sh",
    clint_addr: int = 0x11000000,
    uart_irq: int = 1,
    plic_ndev: int = 4,
    timebase_hz: int = 1_000_000,
    mmu_type: str = "none",
    rsv_entries=None,
) -> bytes:
    f = FdtBuilder()
    f.begin_node("")
    f.prop_u32("#address-cells", 1)
    f.prop_u32("#size-cells", 1)
    f.prop_str("compatible", "vexiiriscv,psram-a7-35t")
    f.prop_str("model", "Artix-7 35T VexiiRiscv-Linux32 + 8MiB ESP-PSRAM64H")

    f.begin_node("chosen")
    f.prop_str("bootargs", bootargs)
    f.prop_str("stdout-path", "/soc/serial@10000000:115200n8")
    f.end_node()

    f.begin_node("cpus")
    f.prop_u32("#address-cells", 1)
    f.prop_u32("#size-cells", 0)
    f.prop_u32("timebase-frequency", timebase_hz)

    f.begin_node("cpu@0")
    f.prop_str("device_type", "cpu")
    f.prop_u32("reg", 0)
    f.prop_str("status", "okay")
    f.prop_str("compatible", "riscv")
    f.prop_str("riscv,isa", "rv32imac")
    f.prop_str("mmu-type", f"riscv,{mmu_type}")
    f.prop_u32("clock-frequency", 100_000_000)

    f.begin_node("interrupt-controller")
    f.prop_u32("#interrupt-cells", 1)
    f.prop("interrupt-controller")
    f.prop_str("compatible", "riscv,cpu-intc")
    f.prop_u32("phandle", 1)
    f.end_node()

    f.end_node()  # cpu@0
    f.end_node()  # cpus

    f.begin_node("memory@80000000")
    f.prop_str("device_type", "memory")
    f.prop_u32("reg", 0x80000000, mem_size)
    f.end_node()

    f.begin_node("soc")
    f.prop_u32("#address-cells", 1)
    f.prop_u32("#size-cells", 1)
    f.prop_str("compatible", "simple-bus")
    f.prop("ranges")

    f.begin_node(f"clint@{clint_addr:x}")
    f.prop_str("compatible", "sifive,clint0", "riscv,clint0")
    f.prop_u32("reg", clint_addr, 0x00010000)
    f.prop_u32("interrupts-extended", 1, 3, 1, 7)
    f.end_node()

    f.begin_node("interrupt-controller@c000000")
    f.prop_u32("#interrupt-cells", 1)
    f.prop_str("compatible", "sifive,plic-1.0.0", "riscv,plic0")
    f.prop_u32("reg", 0x0C000000, 0x00400000)
    f.prop("interrupt-controller")
    f.prop_u32("riscv,ndev", plic_ndev)
    f.prop_u32("interrupts-extended", 1, 11, 1, 9)
    f.prop_u32("phandle", 2)
    f.end_node()

    f.begin_node("serial@10000000")
    f.prop_str("compatible", "ns16550a")
    f.prop_u32("reg", 0x10000000, 0x100)
    f.prop_u32("clock-frequency", 100_000_000)
    f.prop_u32("current-speed", 115200)
    f.prop_u32("reg-io-width", 1)
    f.prop_u32("reg-shift", 0)
    f.prop_u32("interrupt-parent", 2)
    f.prop_u32("interrupts", uart_irq)
    f.prop_str("status", "okay")
    f.end_node()

    f.end_node()  # soc
    f.end_node()  # /
    return f.finish(rsv_entries=rsv_entries)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--clint", type=lambda x: int(x, 0), default=0x11000000)
    ap.add_argument("--uart-irq", type=int, default=1)
    ap.add_argument("--plic-ndev", type=int, default=4)
    ap.add_argument("--mem-size", type=lambda x: int(x, 0), default=0x00800000)
    ap.add_argument("--timebase", type=int, default=1_000_000)
    ap.add_argument("--mmu", choices=["none", "sv32"], default="none")
    ap.add_argument(
        "--bootargs",
        default="earlycon=uart8250,mmio,0x10000000,115200n8 console=ttyS0,115200n8 rdinit=/bin/sh",
    )
    ap.add_argument("--reserve-top-kb", type=int, default=4)
    args = ap.parse_args()
    rsv = []
    if args.reserve_top_kb > 0:
        rsv_bytes = args.reserve_top_kb * 1024
        rsv.append((0x80000000 + args.mem_size - rsv_bytes, rsv_bytes))
    dtb = build_dtb(
        mem_size=args.mem_size,
        bootargs=args.bootargs,
        clint_addr=args.clint,
        uart_irq=args.uart_irq,
        plic_ndev=args.plic_ndev,
        timebase_hz=args.timebase,
        mmu_type=args.mmu,
        rsv_entries=rsv,
    )
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    Path(args.output).write_bytes(dtb)
    print(f"DTB_OK: {len(dtb)} bytes -> {args.output} (rsv={[(hex(a), hex(s)) for a, s in rsv]})")


if __name__ == "__main__":
    main()
