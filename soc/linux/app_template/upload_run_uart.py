#!/usr/bin/env python3
"""Upload a small bFLT binary to the live Linux shell over UART via base64 and execute it."""
import argparse
import base64
import time
import serial


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="COM17")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--file", required=True)
    ap.add_argument("--remote", default="/tmp/hello")
    args = ap.parse_args()

    raw = open(args.file, "rb").read()
    b64 = base64.b64encode(raw).decode("ascii")

    ser = serial.Serial(args.port, args.baud, timeout=0.2)
    ser.reset_input_buffer()
    ser.write(b"\n")
    time.sleep(0.2)
    ser.read(4096)

    # Stream base64 in 60-char lines so UART RX FIFO (64B) never overflows
    ser.write(f"cat << 'EOF' | base64 -d > {args.remote}\n".encode("ascii"))
    time.sleep(0.15)
    for i in range(0, len(b64), 60):
        ser.write((b64[i:i + 60] + "\n").encode("ascii"))
        time.sleep(0.03)
    ser.write(b"EOF\n")
    time.sleep(0.3)
    ser.read(4096)

    ser.write(f"chmod +x {args.remote} && {args.remote}\n".encode("ascii"))
    t0 = time.time()
    out = bytearray()
    while time.time() - t0 < 4.0:
        d = ser.read(4096)
        if d:
            out.extend(d)
        elif out:
            break
    ser.close()
    print(out.decode("utf-8", "replace"))


if __name__ == "__main__":
    main()
