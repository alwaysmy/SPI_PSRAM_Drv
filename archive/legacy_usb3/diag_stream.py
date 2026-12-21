# -*- coding: utf-8 -*-
# diag_stream.py : dide IP 读流诊断——每次 read 的返回长度分布与吞吐（判断短包对主机侧的影响）
import usb.core, time, collections, sys

dev = usb.core.find(idVendor=0x33AA, idProduct=0x0000)
if dev is None:
    print("device not found"); sys.exit(2)
try:
    dev.set_configuration()
except usb.core.USBError:
    pass
dev.ctrl_transfer(0x40, 0xB2, 0x0F, 0, 0, 5000)
time.sleep(0.3)

CHUNK = int(sys.argv[1]) if len(sys.argv) > 1 else 32768
DUR = float(sys.argv[2]) if len(sys.argv) > 2 else 1.0
hist = collections.Counter()
total = 0
calls = 0
t_start = time.perf_counter()
first = None
last = None
while time.perf_counter() - t_start < DUR:
    r = dev.read(0x81, CHUNK, 5000)
    n = len(r)
    hist[n] += 1
    total += n
    calls += 1
    now = time.perf_counter()
    if first is None:
        first = now
    last = now
t_end = time.perf_counter()
print("chunk=%d dur=%.2fs calls=%d total=%d B" % (CHUNK, t_end - t_start, calls, total))
print("throughput (incl. first-call latency): %.2f MB/s" % (total / (t_end - t_start) / 1e6))
if calls > 1 and last > first:
    print("throughput (first..last call): %.2f MB/s, %.0f calls/s" % (total / (last - first) / 1e6, (calls - 1) / (last - first)))
print("return-size histogram (top 8):", hist.most_common(8))
