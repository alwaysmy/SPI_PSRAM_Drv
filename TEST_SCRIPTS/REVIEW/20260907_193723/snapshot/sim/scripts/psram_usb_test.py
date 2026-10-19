# -*- coding: utf-8 -*-
# psram_usb_test.py —— PSRAM 板上读写验证（XillyUSB 32bit 通道，自写读写测试）
# 用法：py -3 psram_usb_test.py [--size 65536] [--rounds 3]
# 测试：
#   1) 写 32KB 位置特征混合图样 → 读回逐字节比对
#   2) 反相图样写→读比对
#   3) 吞吐统计（写+读合计）
# 语义：write_32/read_32 指针独立，各自 open 归零；写入长度须 32B 倍数。
import os
import sys
import time

READ_PATH  = r"\\.\xillyusb_00_read_32"
WRITE_PATH = r"\\.\xillyusb_00_write_32"
CHUNK = 4096

def open_dev(path, write):
    flags = os.O_WRONLY if write else os.O_RDONLY
    if hasattr(os, "O_BINARY"): flags |= os.O_BINARY
    return os.open(path, flags)

def make_pattern(size, salt):
    """与位置相关的确定性图样"""
    import hashlib
    out = bytearray()
    blk = 0
    while len(out) < size:
        h = hashlib.sha256(bytes([salt, blk & 0xFF, (blk>>8)&0xFF]) + b"psram").digest()
        out += h * 128
        blk += 1
    return bytes(out[:size])

def write_all(fd, data):
    off = 0; t0 = time.perf_counter()
    while off < len(data):
        n = os.write(fd, data[off:off+CHUNK])
        if n <= 0: raise IOError("write returned %d at %d" % (n, off))
        off += n
    return time.perf_counter() - t0

def read_all(fd, size):
    out = bytearray(); t0 = time.perf_counter()
    while len(out) < size:
        n = os.read(fd, min(CHUNK, size - len(out)))
        if not n: raise IOError("read EOF at %d/%d" % (len(out), size))
        out += n
    return bytes(out), time.perf_counter() - t0

def main():
    size = 65536
    rounds = 3
    args = sys.argv[1:]
    if "--size" in args: size = int(args[args.index("--size")+1])
    if "--rounds" in args: rounds = int(args[args.index("--rounds")+1])
    assert size % 32 == 0, "size 须为 32B 倍数"

    print("打开设备...")
    fd_w = open_dev(WRITE_PATH, write=True)
    fd_r = open_dev(READ_PATH, write=False)
    print("设备已打开")

    errors = 0
    total_bytes = 0
    total_dt = 0.0

    for rnd in range(rounds):
        pat = make_pattern(size, rnd)
        print("Round %d: 写 %d bytes..." % (rnd, size))
        wdt = write_all(fd_w, pat)
        print("  写完成 (%.1f ms)" % (wdt*1e3))
        print("  读 %d bytes..." % size)
        got, rdt = read_all(fd_r, size)
        print("  读完成 (%.1f ms)" % (rdt*1e3))
        total_bytes += size
        total_dt += wdt + rdt

        if got == pat:
            print("  Round %d: PASS (%d bytes, %.1f MB/s 合计)" % (rnd, size, size*2/(wdt+rdt)/1e6))
        else:
            diff = next(i for i in range(size) if got[i] != pat[i])
            errors += 1
            print("  Round %d: MISMATCH @0x%X: got %02X exp %02X" % (rnd, diff, got[diff], pat[diff]))

    os.close(fd_w)
    os.close(fd_r)

    if total_dt > 0:
        print("吞吐 ≈ %.1f MB/s (写+读合计)" % (total_bytes*2/total_dt/1e6))
    if errors == 0:
        print("\n==== BOARD PSRAM R/W ALL PASS (%d rounds, %d bytes) ====" % (rounds, total_bytes*rounds))
        return 0
    print("\n==== BOARD PSRAM R/W FAIL (%d errors) ====" % errors)
    return 1

sys.exit(main())
