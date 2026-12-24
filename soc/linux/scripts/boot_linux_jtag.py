#!/usr/bin/env python3
"""
boot_linux_jtag.py : Load Linux Image + DTB into PSRAM via 19E80DA JTAG (OpenOCD)
and boot on VexiiRiscvLinux32Axi4, then verify or open interactive COM17 console.
"""
import argparse
import os
import socket
import subprocess
import sys
import threading
import time
import serial

DEFAULT_OPENOCD = r"D:\MyPrograms\1_DevTool\0_HardDev\MCU_Tool\1_MCUprogrammer\openocd-0.12.0+dev-x64-win\openocd.exe"
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
SOC_DIR = os.path.abspath(os.path.join(SCRIPT_DIR, "..", ".."))
WT_DIR = os.path.abspath(os.path.join(SOC_DIR, ".."))
DEFAULT_IMAGE = os.path.join(WT_DIR, "build", "linux_images", "linux-6.5.12", "Image")
DEFAULT_DTB = os.path.join(WT_DIR, "build", "linux_images", "vexii_psram_35t.dtb")
DEFAULT_CFG = os.path.join(SOC_DIR, "tools", "openocd_bscane2.cfg")
DEFAULT_RBB = os.path.join(SOC_DIR, "tools", "ftd2xx_rbb.py")


def port_open(host: str, port: int) -> bool:
    try:
        with socket.create_connection((host, port), timeout=0.3):
            return True
    except OSError:
        return False


def ensure_rbb(serial_sn: str, port: int):
    if port_open("127.0.0.1", port):
        print(f"[JTAG] Reusing existing remote_bitbang on 127.0.0.1:{port}")
        return None
    print(f"[JTAG] Starting ftd2xx_rbb.py (--serial {serial_sn} --port {port}) ...")
    proc = subprocess.Popen(
        [sys.executable, DEFAULT_RBB, "--serial", serial_sn, "--port", str(port)],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    t0 = time.time()
    while time.time() - t0 < 5.0:
        if port_open("127.0.0.1", port):
            return proc
        if proc.poll() is not None:
            out = proc.stdout.read().decode("utf-8", "replace")
            raise RuntimeError(f"ftd2xx_rbb.py exited early:\n{out}")
        time.sleep(0.1)
    proc.terminate()
    raise RuntimeError("Timed out waiting for ftd2xx_rbb.py on port " + str(port))


def run_openocd_boot(openocd_exe: str, cfg: str, image: str, dtb: str,
                     img_addr: int, dtb_addr: int, fencei_pc: int):
    img_posix = image.replace("\\", "/")
    dtb_posix = dtb.replace("\\", "/")
    cmds = [
        f'echo "OCD: Loading Image ({os.path.getsize(image)} bytes) -> 0x{img_addr:08x} ..."',
        f'load_image "{img_posix}" 0x{img_addr:08x} bin',
        f'echo "OCD: Loading DTB ({os.path.getsize(dtb)} bytes) -> 0x{dtb_addr:08x} ..."',
        f'load_image "{dtb_posix}" 0x{dtb_addr:08x} bin',
        "reg mie 0",
        "reg satp 0",
        f"reg pc 0x{fencei_pc:08x}",
        "step",
        "reg a0 0",
        f"reg a1 0x{dtb_addr:08x}",
        f"reg pc 0x{img_addr:08x}",
        'echo "OCD: Resuming Linux kernel ..."',
        "resume",
        "shutdown",
    ]
    cmd = [openocd_exe, "-f", cfg, "-c", "; ".join(cmds)]
    t0 = time.time()
    res = subprocess.run(cmd, capture_output=True, text=True)
    dt = time.time() - t0
    print(f"[OCD] Finished in {dt:.2f}s (rc={res.returncode})")
    if res.stdout:
        print(res.stdout.strip())
    if res.stderr:
        for line in res.stderr.splitlines():
            if any(k in line for k in ("Error", "Warn", "bytes written", "[OCD]", "halted", "XLEN")):
                print("  " + line)
    if res.returncode != 0:
        print(res.stderr)
        raise RuntimeError(f"OpenOCD failed with rc={res.returncode}")


def verify_uart(port: str, baud: int, boot_timeout: float):
    ser = serial.Serial(port, baud, timeout=0.1)
    buf = bytearray()
    t0 = time.time()
    shell_ready = False
    print(f"\n[UART] Listening on {port} @ {baud} ...")
    while time.time() - t0 < boot_timeout:
        chunk = ser.read(4096)
        if chunk:
            buf.extend(chunk)
            sys.stdout.write(chunk.decode("utf-8", "replace"))
            sys.stdout.flush()
            tail = buf[-512:].decode("utf-8", "replace")
            if ("/ #" in tail or "~ #" in tail or "can't access tty" in tail or
                    "Please press Enter" in tail or "Run /bin/sh as init" in tail):
                if not shell_ready and ("/ #" in tail or "~ #" in tail or "can't access tty" in tail):
                    shell_ready = True
                    break
        if time.time() - t0 > 6.0 and not shell_ready and (int((time.time() - t0) * 10) % 20 == 0):
            ser.write(b"\r\n")
            time.sleep(0.15)

    if not shell_ready:
        # Send newline to see if prompt responds
        ser.write(b"\r\n")
        time.sleep(0.6)
        chunk = ser.read(4096)
        if chunk:
            buf.extend(chunk)
            sys.stdout.write(chunk.decode("utf-8", "replace"))
            sys.stdout.flush()

    cmds = [
        "mount -t proc proc /proc 2>/dev/null; uname -a",
        "cat /proc/cpuinfo",
        "free",
        "ls /",
        "uptime",
    ]
    print("\n\n[VERIFY] Sending interactive shell commands ...")
    for c in cmds:
        ser.write((c + "\n").encode("ascii"))
        time.sleep(0.8)
        out = b""
        t_c = time.time()
        while time.time() - t_c < 1.5:
            d = ser.read(4096)
            if d:
                out += d
                sys.stdout.write(d.decode("utf-8", "replace"))
                sys.stdout.flush()
            else:
                if out:
                    break
    ser.close()


def interactive_console(port: str, baud: int):
    import msvcrt
    ser = serial.Serial(port, baud, timeout=0.05)
    stop_evt = threading.Event()

    def rx_loop():
        while not stop_evt.is_set():
            d = ser.read(1024)
            if d:
                sys.stdout.write(d.decode("utf-8", "replace"))
                sys.stdout.flush()

    t = threading.Thread(target=rx_loop, daemon=True)
    t.start()
    print(f"\n[CONSOLE] Connected to {port} @ {baud}. Press Ctrl+] to exit.\n")
    try:
        while True:
            if msvcrt.kbhit():
                ch = msvcrt.getch()
                if ch == b"\x1d":  # Ctrl+]
                    break
                ser.write(ch)
            else:
                time.sleep(0.01)
    finally:
        stop_evt.set()
        t.join(timeout=0.5)
        ser.close()
        print("\n[CONSOLE] Disconnected.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--openocd", default=DEFAULT_OPENOCD)
    ap.add_argument("--cfg", default=DEFAULT_CFG)
    ap.add_argument("--image", default=DEFAULT_IMAGE)
    ap.add_argument("--dtb", default=DEFAULT_DTB)
    ap.add_argument("--serial-sn", default="19E80DA")
    ap.add_argument("--rbb-port", type=int, default=9824)
    ap.add_argument("--img-addr", type=lambda s: int(s, 0), default=0x80000000)
    ap.add_argument("--dtb-addr", type=lambda s: int(s, 0), default=0x807F0000)
    ap.add_argument("--fencei-pc", type=lambda s: int(s, 0), default=0x0000037C)
    ap.add_argument("--port", default="COM17")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--boot-timeout", type=float, default=20.0)
    ap.add_argument("--verify", action="store_true")
    ap.add_argument("--console", action="store_true")
    ap.add_argument("--no-load", action="store_true")
    args = ap.parse_args()

    rbb_proc = None
    try:
        if not args.no_load:
            rbb_proc = ensure_rbb(args.serial_sn, args.rbb_port)
            # Start UART listener thread BEFORE OpenOCD resume if verifying, or open right after?
            # Actually UART FIFO is 64B, so let's start capturing UART in a thread while OpenOCD runs!
            if args.verify:
                ser = serial.Serial(args.port, args.baud, timeout=0.1)
                ser.reset_input_buffer()
                captured = bytearray()
                stop_cap = threading.Event()

                def cap_fn():
                    while not stop_cap.is_set():
                        d = ser.read(4096)
                        if d:
                            captured.extend(d)
                            sys.stdout.write(d.decode("utf-8", "replace"))
                            sys.stdout.flush()

                th = threading.Thread(target=cap_fn, daemon=True)
                th.start()
                try:
                    run_openocd_boot(args.openocd, args.cfg, args.image, args.dtb,
                                     args.img_addr, args.dtb_addr, args.fencei_pc)
                    t0 = time.time()
                    shell_ready = False
                    while time.time() - t0 < args.boot_timeout:
                        tail = captured[-512:].decode("utf-8", "replace")
                        if "/ #" in tail or "~ #" in tail or "can't access tty" in tail:
                            shell_ready = True
                            break
                        time.sleep(0.2)
                    if not shell_ready:
                        ser.write(b"\r\n")
                        time.sleep(1.0)
                    print("\n\n[VERIFY] Sending interactive shell commands ...")
                    for c in [
                        "mount -t proc proc /proc 2>/dev/null; uname -a",
                        "cat /proc/cpuinfo",
                        "free",
                        "ls /",
                        "uptime",
                    ]:
                        ser.write((c + "\n").encode("ascii"))
                        time.sleep(1.2)
                finally:
                    stop_cap.set()
                    th.join(timeout=1.0)
                    ser.close()
            else:
                run_openocd_boot(args.openocd, args.cfg, args.image, args.dtb,
                                 args.img_addr, args.dtb_addr, args.fencei_pc)
        if args.console:
            interactive_console(args.port, args.baud)
    finally:
        if rbb_proc is not None:
            rbb_proc.terminate()


if __name__ == "__main__":
    main()
