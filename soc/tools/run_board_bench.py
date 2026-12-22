import sys
import time
import serial

def main():
    port = sys.argv[1] if len(sys.argv) > 1 else "COM17"
    cmd = sys.argv[2] if len(sys.argv) > 2 else "a"
    timeout_s = float(sys.argv[3]) if len(sys.argv) > 3 else 120.0

    ser = serial.Serial(port, 115200, timeout=0.5)
    try:
        time.sleep(0.2)
        ser.reset_input_buffer()
        ser.write(cmd.encode("ascii"))
        ser.flush()

        buf = bytearray()
        t0 = time.time()
        last_rx = t0
        while time.time() - t0 < timeout_s:
            chunk = ser.read(512)
            if chunk:
                buf.extend(chunk)
                sys.stdout.write(chunk.decode("utf-8", "replace"))
                sys.stdout.flush()
                last_rx = time.time()
                if b"==== FULL BOARD BENCHMARK SUITE DONE ====" in buf:
                    break
                if cmd != "a" and b"Select> " in buf:
                    break
            else:
                if cmd != "a" and len(buf) > 0 and (time.time() - last_rx > 3.0):
                    break
        print(f"\n[HOST] Done in {time.time() - t0:.2f}s, total {len(buf)} bytes.")
    finally:
        ser.close()

if __name__ == "__main__":
    main()
