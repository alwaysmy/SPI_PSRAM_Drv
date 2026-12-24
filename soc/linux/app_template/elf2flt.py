#!/usr/bin/env python3
"""
elf2flt.py : Minimal pure-Python ELF32-RISCV -> Linux bFLT v4 (FLAT_FLAG_RAM) converter.
Requires position-independent (-mcmodel=medany -fno-jump-tables) ELF linked with bflt.ld
where .text starts at 0x40 and symbols __data_start, __data_end, __bss_end are defined.
"""
import argparse
import struct
import sys


def parse_elf32(data: bytes):
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 1:
        raise ValueError("Not a little-endian ELF32 file")
    e_entry, e_phoff, e_shoff = struct.unpack_from("<III", data, 24)
    e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHHHH", data, 42)

    # Read section headers
    shstr_off = struct.unpack_from("<I", data, e_shoff + e_shstrndx * e_shentsize + 16)[0]
    sections = []
    symtab = None
    strtab = None
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, sh_type, sh_flags, sh_addr, sh_offset, sh_size, sh_link, sh_info, sh_align, sh_entsize = \
            struct.unpack_from("<IIIIIIIIII", data, off)
        end = data.find(b"\x00", shstr_off + sh_name)
        name = data[shstr_off + sh_name:end].decode("ascii", "replace")
        sec = {
            "name": name, "type": sh_type, "flags": sh_flags,
            "addr": sh_addr, "offset": sh_offset, "size": sh_size,
            "link": sh_link, "entsize": sh_entsize,
        }
        sections.append(sec)
        if sh_type == 2:  # SHT_SYMTAB
            symtab = sec

    if symtab is None:
        raise ValueError("ELF has no symtab; do not strip before elf2flt.py")
    strtab = sections[symtab["link"]]

    syms = {}
    n_syms = symtab["size"] // symtab["entsize"]
    for i in range(n_syms):
        off = symtab["offset"] + i * symtab["entsize"]
        st_name, st_value, st_size, st_info, st_other, st_shndx = struct.unpack_from("<IIIBBH", data, off)
        end = data.find(b"\x00", strtab["offset"] + st_name)
        name = data[strtab["offset"] + st_name:end].decode("ascii", "replace")
        syms[name] = st_value

    return e_entry, sections, syms


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("elf", help="Input ELF32 file")
    ap.add_argument("out", help="Output bFLT v4 file")
    ap.add_argument("--stack-size", type=int, default=8192)
    args = ap.parse_args()

    elf = open(args.elf, "rb").read()
    entry, sections, syms = parse_elf32(elf)

    for req in ("__data_start", "__data_end", "__bss_end"):
        if req not in syms:
            raise SystemExit(f"Missing linker symbol {req} (use bflt.ld)")

    data_start = syms["__data_start"]
    data_end = syms["__data_end"]
    bss_end = syms["__bss_end"]

    if entry != 0x40:
        print(f"[WARN] entry=0x{entry:x} (expected 0x40)", file=sys.stderr)

    # Build contiguous flat image for [0x40 .. data_end)
    payload_len = data_end - 0x40
    payload = bytearray(payload_len)
    for sec in sections:
        # SHT_PROGBITS (1) and SHF_ALLOC (2)
        if sec["type"] == 1 and (sec["flags"] & 2) and sec["size"] > 0:
            dst = sec["addr"] - 0x40
            if dst < 0 or dst + sec["size"] > payload_len:
                raise SystemExit(f"Section {sec['name']} @ 0x{sec['addr']:x} out of [0x40, 0x{data_end:x})")
            payload[dst:dst + sec["size"]] = elf[sec["offset"]:sec["offset"] + sec["size"]]

    # bFLT v4 header (64 bytes, big-endian)
    FLAT_FLAG_RAM = 0x0001
    hdr = struct.pack(
        ">4sIIIIIIIIIIIIIII",
        b"bFLT",
        4,              # rev
        entry,          # entry (0x40)
        data_start,     # data_start
        data_end,       # data_end
        bss_end,        # bss_end
        args.stack_size,# stack_size
        data_end,       # reloc_start
        0,              # reloc_count
        FLAT_FLAG_RAM,  # flags
        0,              # build_date
        0, 0, 0, 0, 0,  # filler[5]
    )
    assert len(hdr) == 64

    with open(args.out, "wb") as f:
        f.write(hdr)
        f.write(payload)

    print(
        f"BFLT_OK: {args.out} ({len(hdr)+len(payload)} B) "
        f"entry=0x{entry:x} data=0x{data_start:x}..0x{data_end:x} bss_end=0x{bss_end:x} stack={args.stack_size}"
    )


if __name__ == "__main__":
    main()
