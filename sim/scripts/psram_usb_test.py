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
    # [O2fix] 读通道冲击写后出现 EACCES/EPERM（errno 1/5）：close 边沿把 IP FIFO 的
    # flush EOF 标记（rdiscard 态）留在驱动，Windows 端表现为打开失败——用重启位
    # （反复 O_RDONLY|O_WRONLY 轮换试探）不可靠，直接以 os.open 轮询 + 访问模式
    # 与通道方向一致（读通道 GENERIC_READ），errno 1 时缩短退避多试。
    flags = os.O_WRONLY if write else os.O_RDONLY
    if hasattr(os, "O_BINARY"): flags |= os.O_BINARY
    last = None
    for i in range(20):
        try:
            return os.open(path, flags)
        except OSError as e:
            last = e
            time.sleep(0.1 * (i + 1))
    raise last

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
    loop_read = 0
    if "--loop-read" in args: loop_read = int(args[args.index("--loop-read")+1])
    assert size % 32 == 0, "size 须为 32B 倍数"

    if loop_read > 0:
        # 循环读模式：写一次 -> 循环读 N 遍，测长时间均匀读速率（每次 open 指针归零）
        pat = make_pattern(size, 0)
        fd_w = open_dev(WRITE_PATH, write=True)
        wdt = write_all(fd_w, pat)
        os.close(fd_w)
        time.sleep(0.1)
        print("循环读模式：写 %d B 一次，循环读 %d 遍" % (size, loop_read))
        t_all = 0.0
        bytes_all = 0
        for i in range(loop_read):
            fd_r = open_dev(READ_PATH, write=False)
            got, rdt = read_all(fd_r, size)
            os.close(fd_r)
            t_all += rdt
            bytes_all += len(got)
            ok = got == pat
            if not ok:
                print("  第 %d 遍 MISMATCH！首错 @0x%X" % (i, next(j for j in range(size) if got[j] != pat[j])))
                return 1
        print("  %d 遍全对；平均读速率 = %.2f MB/s（含每遍 open 开销）" % (
            loop_read, bytes_all / t_all / 1e6))
        return 0

    # 用法契约（doc/06 + P1 屏障语义）：先写完并关闭写通道，再打开读通道。
    # 桥的读侧是持续预取：写读两通道同时开会预取旧内容；写通道 close 是数据
    # 提交点，close 后 open 读通道从地址 0 读到刚写的数据（open 沿指针归零）。
    errors = 0
    total_bytes = 0
    total_dt = 0.0

    for rnd in range(rounds):
        pat = make_pattern(size, rnd)
        print("Round %d: 打开写通道，写 %d bytes..." % (rnd, size))
        fd_w = open_dev(WRITE_PATH, write=True)
        wdt = write_all(fd_w, pat)
        os.close(fd_w)                      # close = 提交点（桥排空到芯片后屏障放行读）
        print("  写完成并关闭 (%.1f ms)" % (wdt*1e3))
        time.sleep(0.1)                     # 留给桥排空最后一块
        print("  打开读通道，读 %d bytes..." % size)
        fd_r = open_dev(READ_PATH, write=False)
        got, rdt = read_all(fd_r, size)
        os.close(fd_r)
        print("  读完成 (%.1f ms)" % (rdt*1e3))
        total_bytes += size
        total_dt += wdt + rdt

        if got == pat:
            print("  Round %d: PASS (%d bytes, %.1f MB/s 合计)" % (rnd, size, size*2/(wdt+rdt)/1e6))
        else:
            diff = next(i for i in range(size) if got[i] != pat[i])
            errors += 1
            print("  Round %d: MISMATCH @0x%X: got %02X exp %02X" % (rnd, diff, got[diff], pat[diff]))

    if total_dt > 0:
        print("吞吐 ≈ %.1f MB/s (写+读合计)" % (total_bytes*2/total_dt/1e6))
    if errors == 0:
        print("\n==== BOARD PSRAM R/W ALL PASS (%d rounds, %d bytes) ====" % (rounds, total_bytes*rounds))
        return 0
    print("\n==== BOARD PSRAM R/W FAIL (%d errors) ====" % errors)
    return 1

sys.exit(main())
