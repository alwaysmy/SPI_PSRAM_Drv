# -*- coding: utf-8 -*-
# psram_usb3_test.py —— dide USB3 IP + PSRAM 板上读写验证（pyusb bulk）
#
# 通道映射：EP1 OUT(0x01) 写 / EP1 IN(0x81) 读 / EP3 OUT(0x03) 调试地址 / EP2 IN(0x82) 调试值
# 用法：py -3 psram_usb3_test.py [--size N] [--rounds N] [--loop-read N]
# 连接时自动发 B2 使能（bit0=32IN bit1=32OUT bit2=8IN bit3=8OUT）→ 0x0F 全开

import sys, time, hashlib
import usb.core

VID, PID = 0x33AA, 0x0000
EP_OUT32, EP_IN32 = 0x01, 0x81
EP_OUT8,  EP_IN8  = 0x03, 0x82

def find_and_config():
    dev = usb.core.find(idVendor=VID, idProduct=PID)
    if dev is None:
        raise IOError("USB3 device 33AA:0000 not found")
    if dev.speed != 5:  # SuperSpeed
        print("WARNING: not SuperSpeed (speed=%d)" % dev.speed)
    # pyusb/libusb 自动 SET_CONFIGURATION
    try:
        dev.set_configuration()
    except usb.core.USBError:
        pass  # already configured
    return dev

def vendor_req(dev, bRequest, wValue, wLength=0, data=None):
    """EP0 vendor control transfer（BMRT=0100 vendor）"""
    return dev.ctrl_transfer(0x40, bRequest, wValue, 0, data if data is not None else wLength, 5000)

def stream_enable(dev, mask):
    vendor_req(dev, 0xB2, mask, 0)

def bulk_write(dev, ep, data, timeout=10000):
    off = 0
    while off < len(data):
        off += dev.write(ep, data[off:off + 1024 * 32], timeout)
    return off

def bulk_read(dev, ep, size, timeout=10000):
    out = b""
    while len(out) < size:
        chunk = dev.read(ep, min(size - len(out), 1024 * 32), timeout)
        if not len(chunk):
            raise IOError("bulk read EOF at %d/%d" % (len(out), size))
        out += bytes(chunk)
    return out

def read_dbg(dev, addr):
    """8bit 调试寄存器读：发 1 字节地址到 EP3，从 EP2 收 1 字节值"""
    dev.write(EP_OUT8, bytes([addr]), 1000)
    t0 = time.time()
    while time.time() - t0 < 1.0:
        try:
            r = dev.read(EP_IN8, 1, 50)
            if len(r):
                return r[0]
        except usb.core.USBError:
            pass
    raise IOError("dbg reg 0x%02X timeout" % addr)

def make_pattern(size, salt):
    out = bytearray()
    blk = 0
    while len(out) < size:
        h = hashlib.sha256(bytes([salt, blk & 0xFF, (blk >> 8) & 0xFF]) + b"psram").digest()
        out += h * 128
        blk += 1
    return bytes(out[:size])

def main():
    size, rounds, loop_read = 32768, 3, 0
    args = sys.argv[1:]
    if "--size" in args: size = int(args[args.index("--size") + 1])
    if "--rounds" in args: rounds = int(args[args.index("--rounds") + 1])
    if "--loop-read" in args: loop_read = int(args[args.index("--loop-read") + 1])

    print("连接 USB3 设备...")
    dev = find_and_config()
    print("已连接，发 B2 使能 0x0F...")
    stream_enable(dev, 0x0F)
    time.sleep(0.05)
    # 验证调试通道
    magic = read_dbg(dev, 0x00)
    print("dbg magic = 0x%02X（期望 0xA6）%s" % (magic, "OK" if magic == 0xA6 else "MISMATCH"))
    tst = read_dbg(dev, 0x01)
    print("自测 tst=%d（6=PASS）" % tst)

    errors = 0
    if loop_read > 0:
        pat = make_pattern(size, 0)
        stream_enable(dev, 0x0D)  # 关写（bit1=0），读开
        time.sleep(0.1)
        # 先写一次数据
        stream_enable(dev, 0x0F)
        bulk_write(dev, EP_OUT32, pat)
        stream_enable(dev, 0x0D)  # 失能写=地址归零
        time.sleep(0.05)
        stream_enable(dev, 0x0F)
        t_all = 0.0
        for i in range(loop_read):
            stream_enable(dev, 0x0D)  # 读使能下降沿归零
            t0 = time.perf_counter()
            got = bulk_read(dev, EP_IN32, size)
            dt = time.perf_counter() - t0
            t_all += dt
            if got != pat:
                d = next(j for j in range(size) if got[j] != pat[j])
                print("  第 %d 遍 MISMATCH @0x%X: got %02X exp %02X" % (i, d, got[d], pat[d]))
                return 1
        print("  %d 遍全对；平均读速率 = %.2f MB/s" % (loop_read, size * loop_read / t_all / 1e6))
        return 0

    for rnd in range(rounds):
        pat = make_pattern(size, rnd)
        # 写：B2 失能→使能（归零地址）→写→失能（提交）
        stream_enable(dev, 0x0D)
        t0 = time.perf_counter()
        bulk_write(dev, EP_OUT32, pat)
        wdt = time.perf_counter() - t0
        stream_enable(dev, 0x0D)   # 写失能=提交+归零
        time.sleep(0.05)
        # 读：使能→读→失能
        stream_enable(dev, 0x0F)
        t0 = time.perf_counter()
        got = bulk_read(dev, EP_IN32, size)
        rdt = time.perf_counter() - t0
        stream_enable(dev, 0x0D)
        stream_enable(dev, 0x0F)
        if got == pat:
            print("  Round %d: PASS (写 %.1fms 读 %.1fms)" % (rnd, wdt * 1e3, rdt * 1e3))
        else:
            d = next(j for j in range(size) if got[j] != pat[j])
            errors += 1
            print("  Round %d: MISMATCH @0x%X: got %02X exp %02X" % (rnd, d, got[d], pat[d]))

    if errors == 0:
        print("\n==== BOARD PSRAM R/W ALL PASS (%d rounds, %d bytes) ====" % (rounds, size * rounds))
        return 0
    print("\n==== BOARD PSRAM R/W FAIL (%d errors) ====" % errors)
    return 1

sys.exit(main())
