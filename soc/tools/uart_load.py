#!/usr/bin/env python3
"""
uart_load.py : 通过 BootROM 内置 [L] 命令免重编位流下载并执行 RV32IMAC 二进制固件
用法：
  python soc/tools/uart_load.py COM17 path/to/app.bin --addr 0x80020000 [--entry 0x80020000] [--timeout 10]
"""
import argparse
import struct
import sys
import time
import serial

MAGIC_VEX1 = 0x31584556  # "VEX1" little-endian


def calc_csum(data: bytes) -> int:
    csum = 0
    for b in data:
        csum = (((csum << 5) & 0xFFFFFFFF) | (csum >> 27)) ^ b
    return csum


def main():
    ap = argparse.ArgumentParser(description="Load and run RV32IMAC binary on VexRiscv PSRAM SoC via UART")
    ap.add_argument("port", help="Serial port (e.g. COM17)")
    ap.add_argument("bin_path", help="Flat binary file to upload")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--addr", type=lambda x: int(x, 0), default=0x80020000)
    ap.add_argument("--entry", type=lambda x: int(x, 0), default=None)
    ap.add_argument("--timeout", type=float, default=10.0)
    args = ap.parse_args()

    entry = args.addr if args.entry is None else args.entry
    with open(args.bin_path, "rb") as f:
        payload = f.read()
    if len(payload) == 0:
        sys.exit("ERROR: empty binary")

    csum = calc_csum(payload)
    print(f"[UART_LOAD] port={args.port} file={args.bin_path} size={len(payload)} B "
          f"addr=0x{args.addr:08X} entry=0x{entry:08X} csum=0x{csum:08X}")

    ser = serial.Serial(args.port, args.baud, timeout=0.2)
    try:
        time.sleep(0.15)
        ser.reset_input_buffer()
        ser.write(b"L")
        ser.flush()

        # 等待 VEXLOAD_READY
        t0 = time.time()
        rx = bytearray()
        while time.time() - t0 < 3.0:
            c = ser.read(256)
            if c:
                rx.extend(c)
                if b"VEXLOAD_READY" in rx:
                    break
        if b"VEXLOAD_READY" not in rx:
            sys.exit(f"ERROR: did not receive VEXLOAD_READY (got: {rx!r})")

        # 发送头 + 数据 + 校验和
        hdr = struct.pack("<IIII", MAGIC_VEX1, args.addr, len(payload), entry)
        t_tx0 = time.time()
        ser.write(hdr)
        # 分块发送并小延时防无流控 RX 单字节缓冲溢出（115200 bps ≈ 11.5 KB/s）
        for off in range(0, len(payload), 64):
            ser.write(payload[off:off + 64])
            ser.flush()
            time.sleep(0.002)
        ser.write(struct.pack("<I", csum))
        ser.flush()
        tx_ms = (time.time() - t_tx0) * 1000.0
        print(f"[UART_LOAD] Transmitted in {tx_ms:.1f} ms, waiting for target output...")

        # 收集目标运行输出直到 VEXLOAD_RET 或超时
        out = bytearray()
        t1 = time.time()
        last_rx = t1
        while time.time() - t1 < args.timeout:
            c = ser.read(512)
            if c:
                out.extend(c)
                sys.stdout.write(c.decode("utf-8", "replace"))
                sys.stdout.flush()
                last_rx = time.time()
                if b"VEXLOAD_RET" in out or b"VEXLOAD_ERR" in out:
                    break
            elif len(out) > 0 and (time.time() - last_rx > 2.0):
                break

        if b"VEXLOAD_ERR" in out:
            sys.exit(1)
    finally:
        ser.close()


if __name__ == "__main__":
    main()
