#!/usr/bin/env python3
"""
build_and_test_sv32.py : Build compact S-mode Sv32 MMU test payload, pair with
OpenSBI v1.5.1 (opensbi-riscv32-generic-fw_dynamic.bin) + Sv32 DTB, and verify
on QEMU (--qemu) or real Artix-7 35T 19E80DA hardware (--board).
"""
import argparse
import socket
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path
import serial

SCRIPT_DIR = Path(__file__).resolve().parent
LINUX_DIR = SCRIPT_DIR.parent
SOC_DIR = LINUX_DIR.parent
BUILD_DIR = SCRIPT_DIR / "build"

GCC_BIN = Path(r"C:\MounRiver\MounRiver_Studio3\resources\app\resources\win32\components\WCH\Toolchain\RISC-V Embedded GCC12\bin")
OPENSBI_BIN = Path(r"C:\Program Files\qemu\share\opensbi-riscv32-generic-fw_dynamic.bin")
QEMU_EXE = Path(r"C:\Program Files\qemu\qemu-system-riscv32.exe")
OPENOCD_EXE = Path(r"D:\MyPrograms\1_DevTool\0_HardDev\MCU_Tool\1_MCUprogrammer\openocd-0.12.0+dev-x64-win\openocd.exe")


def build_payload():
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    elf = BUILD_DIR / "sv32_test.elf"
    bin_file = BUILD_DIR / "sv32_test.bin"
    cmd = [
        str(GCC_BIN / "riscv-wch-elf-gcc.exe"),
        "-march=rv32imac_zicsr_zifencei", "-mabi=ilp32",
        "-Os", "-Wall", "-Wextra",
        "-ffreestanding", "-nostdlib", "-nostartfiles",
        "-T", str(SCRIPT_DIR / "sv32_test.ld"),
        str(SCRIPT_DIR / "sv32_test.S"),
        str(SCRIPT_DIR / "sv32_test.c"),
        "-o", str(elf),
    ]
    subprocess.run(cmd, check=True)
    subprocess.run([str(GCC_BIN / "riscv-wch-elf-objcopy.exe"), "-O", "binary", str(elf), str(bin_file)], check=True)
    print(f"[BUILD] sv32_test.bin = {bin_file.stat().st_size} bytes")

    dyn_info = BUILD_DIR / "fw_dynamic_info.bin"
    dyn_info.write_bytes(struct.pack("<IIIIII", 0x4942534F, 2, 0x80080000, 1, 0, 0))

    dtb = BUILD_DIR / "vexii_psram_35t_sv32.dtb"
    subprocess.run([sys.executable, str(LINUX_DIR / "scripts" / "mkdtb.py"), "--mmu", "sv32", "-o", str(dtb)], check=True)
    return bin_file, dyn_info, dtb


def run_qemu():
    elf = BUILD_DIR / "sv32_test.elf"
    print("\n[QEMU] Running OpenSBI v1.5.1 + sv32_test.elf on qemu-system-riscv32 (-m 8M) ...")
    cmd = [
        str(QEMU_EXE), "-M", "virt", "-cpu", "rv32", "-m", "8M",
        "-bios", str(OPENSBI_BIN),
        "-kernel", str(elf),
        "-nographic", "-serial", "mon:stdio",
    ]
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    time.sleep(2.0)
    p.terminate()
    out = p.stdout.read().decode("utf-8", "replace")
    print(out)
    if "ALL 4 OPENSBI + SV32 MMU HARDWARE TESTS PASSED!" not in out:
        raise SystemExit("QEMU Sv32 verification FAILED")


def port_open(host: str, port: int) -> bool:
    try:
        with socket.create_connection((host, port), timeout=0.3):
            return True
    except OSError:
        return False


def run_board(bin_file: Path, dyn_info: Path, dtb: Path, com_port: str, baud: int):
    rbb_proc = None
    if not port_open("127.0.0.1", 9824):
        rbb_proc = subprocess.Popen(
            [sys.executable, str(SOC_DIR / "tools" / "ftd2xx_rbb.py"), "--serial", "19E80DA", "--port", "9824"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        for _ in range(50):
            if port_open("127.0.0.1", 9824):
                break
            time.sleep(0.1)

    ser = None
    captured = bytearray()
    stop_evt = threading.Event()
    th = None
    try:
        ser = serial.Serial(com_port, baud, timeout=0.1)
        ser.reset_input_buffer()
        def rx_fn():
            while not stop_evt.is_set():
                d = ser.read(4096)
                if d:
                    captured.extend(d)
                    sys.stdout.write(d.decode("utf-8", "replace"))
                    sys.stdout.flush()
        th = threading.Thread(target=rx_fn, daemon=True)
        th.start()
    except Exception as e:
        print(f"[UART] {com_port} busy ({e}); output will appear in your open terminal, verifying via JTAG mailbox ...")

    try:
        sbi_p = str(OPENSBI_BIN).replace("\\", "/")
        bin_p = str(bin_file).replace("\\", "/")
        dyn_p = str(dyn_info).replace("\\", "/")
        dtb_p = str(dtb).replace("\\", "/")
        cmds = [
            "riscv set_ebreakm off",
            "riscv set_ebreaks off",
            "riscv set_ebreaku off",
            "mww 0x80202000 0",
            f'load_image "{sbi_p}" 0x80000000 bin',
            f'load_image "{bin_p}" 0x80080000 bin',
            f'load_image "{dyn_p}" 0x807ef000 bin',
            f'load_image "{dtb_p}" 0x807f0000 bin',
            "reg priv 3",
            "reg mie 0",
            "reg satp 0",
            "reg pc 0x0000037c",
            "step",
            "reg a0 0",
            "reg a1 0x807f0000",
            "reg a2 0x807ef000",
            "reg pc 0x80000000",
            "resume",
            "sleep 2000",
            "halt",
            'echo "MB=[mdw 0x80202000 6]"',
            'echo "PC=[reg pc]"',
            'echo "SATP=[reg satp]"',
            'echo "PRIV=[reg priv]"',
            "resume",
            "shutdown",
        ]
        t0 = time.time()
        res = subprocess.run(
            [str(OPENOCD_EXE), "-f", str(SOC_DIR / "tools" / "openocd_bscane2.cfg"), "-c", "; ".join(cmds)],
            capture_output=True, text=True,
        )
        print(f"\n[OCD] OpenSBI + Sv32 run completed in {time.time() - t0:.2f}s (rc={res.returncode})")
        if res.stdout:
            print(res.stdout.strip())
        for line in res.stderr.splitlines():
            if any(k in line for k in ("0x80202000", "pc ", "satp ", "Error", "XLEN")):
                print("  " + line)
        if res.returncode != 0:
            print(res.stderr)
            raise SystemExit(1)

        combined = res.stdout + "\n" + res.stderr
        if "53563332" in combined.lower():
            print("\n[BOARD] REAL HARDWARE OPENSBI + SV32 MMU VERIFICATION PASSED! (JTAG mailbox 0x53563332 verified)")
        elif b"ALL 4 OPENSBI + SV32 MMU HARDWARE TESTS PASSED!" in captured:
            print("\n[BOARD] REAL HARDWARE OPENSBI + SV32 MMU VERIFICATION PASSED!")
        else:
            print(res.stderr[-2000:])
            raise SystemExit("\n[BOARD] Sv32 verification did not reach PASS mailbox!")
    finally:
        stop_evt.set()
        if th is not None:
            th.join(timeout=1.0)
        if ser is not None:
            ser.close()
        if rbb_proc is not None:
            rbb_proc.terminate()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--qemu", action="store_true")
    ap.add_argument("--board", action="store_true")
    ap.add_argument("--port", default="COM17")
    ap.add_argument("--baud", type=int, default=115200)
    args = ap.parse_args()

    bin_file, dyn_info, dtb = build_payload()
    if args.qemu:
        run_qemu()
    if args.board:
        run_board(bin_file, dyn_info, dtb, args.port, args.baud)


if __name__ == "__main__":
    main()
