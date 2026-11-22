# -*- coding: utf-8 -*-
# psram_dbg.py —— 8bit 调试通道 PC 侧读寄存器（write_8 发地址 / read_8 收数据）
# 用法: py -3 psram_dbg.py [all|addr...]   例: py -3 psram_dbg.py all / py -3 psram_dbg.py 10 24 25
import os, sys, time

W8 = r"\\.\xillyusb_00_write_8"
R8 = r"\\.\xillyusb_00_read_8"

def od(p, w):
    f = (os.O_WRONLY if w else os.O_RDONLY) | getattr(os, "O_BINARY", 0)
    for i in range(10):
        try:
            return os.open(p, f)
        except OSError:
            time.sleep(0.3 * (i + 1))
    raise OSError("open fail: " + p)

NAMES = {
    0x00: "magic", 0x01: "tst", 0x02: "dbg_info", 0x03: "flags(init,qpi,cal,err)",
    0x04: "MFID", 0x05: "KGD",
    0x10: "wptr[7:0]", 0x11: "wptr[15:8]", 0x12: "wptr[23:16]",
    0x14: "{wcnt,wsend}", 0x15: "{wskid_n,wissue,wrestart}",
    0x20: "rptr[7:0]", 0x21: "rptr[15:8]", 0x22: "rptr[23:16]",
    0x24: "rwc", 0x25: "rrc", 0x26: "{rden_d,rinflight,rdiscard}",
    0x30: "cnt_wren L0", 0x31: "L1", 0x32: "L2", 0x33: "L3", 0x34: "L4", 0x35: "L5",
    0x38: "cnt_rden L0", 0x39: "L1", 0x3A: "L2", 0x3B: "L3", 0x3C: "L4", 0x3D: "L5",
    0x40: "cnt_rdvalid L0", 0x41: "L1", 0x42: "L2", 0x43: "L3", 0x44: "L4", 0x45: "L5",
    0x48: "cnt_burstdone L0", 0x49: "L1", 0x4A: "L2", 0x4B: "L3", 0x4C: "L4", 0x4D: "L5",
    0x50: "cnt_wrstall L0", 0x51: "L1", 0x52: "L2", 0x53: "L3", 0x54: "L4", 0x55: "L5",
    0x58: "cnt_rdaccept L0", 0x59: "L1", 0x5A: "L2", 0x5B: "L3", 0x5C: "L4", 0x5D: "L5",
}
CNT_BASES = {0x30: "cnt_wren", 0x38: "cnt_rden", 0x40: "cnt_rdvalid",
             0x48: "cnt_burstdone", 0x50: "cnt_wrstall", 0x58: "cnt_rdaccept"}

def read_regs(addrs):
    fw = od(W8, True)
    fr = od(R8, False)
    out = {}
    for a in addrs:
        while True:
            try:
                os.write(fw, bytes([a]))
                break
            except OSError:
                time.sleep(0.05)
        # 等应答
        data = b""
        t0 = time.time()
        while len(data) < 1:
            try:
                b = os.read(fr, 1)
                if b:
                    data += b
                    break
            except OSError:
                pass
            if time.time() - t0 > 2.0:
                data = b"\xEE"
                break
            time.sleep(0.001)
        out[a] = data[0]
    os.close(fw)
    os.close(fr)
    return out

def main():
    args = sys.argv[1:]
    if not args or args[0] == "all":
        addrs = sorted(NAMES.keys())
    else:
        addrs = [int(a, 0) for a in args]
    vals = read_regs(addrs)
    # 打印单值
    for a in addrs:
        print("0x%02X %-28s = 0x%02X (%d)" % (a, NAMES.get(a, "?"), vals[a], vals[a]))
    # 汇总 48 位计数器
    print()
    for base, name in CNT_BASES.items():
        if base in vals:
            bs = [vals.get(base + k) for k in range(6)]
            if all(x is not None for x in bs):
                v = sum(bs[k] << (8 * k) for k in range(6))
                print("%-14s = %d" % (name, v))

if __name__ == "__main__":
    main()
