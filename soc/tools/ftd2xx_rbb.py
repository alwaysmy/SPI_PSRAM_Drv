#!/usr/bin/env python3
"""
ftd2xx_rbb.py : 通过 Windows 原生 ftd2xx.dll (MPSSE) 将板载 19E80DA JTAG 桥接为 OpenOCD remote_bitbang TCP 服务
优点：无需用 Zadig 替换 FTDI 驱动，与 Vivado hw_server 完美共存（使用时确保 Vivado 已关闭硬件目标）。

用法：
  python soc/tools/ftd2xx_rbb.py --serial 19E80DA --port 9824
"""
import argparse
import ctypes
import socket
import sys
import time

FT_OK = 0


class FtdiMpsseJtag:
    def __init__(self, serial_str: str):
        self.ft = ctypes.WinDLL("ftd2xx.dll")
        self.handle = ctypes.c_void_p()
        sn_bytes = serial_str.encode("ascii")
        st = self.ft.FT_OpenEx(sn_bytes, ctypes.c_uint32(1), ctypes.byref(self.handle))  # FT_OPEN_BY_SERIAL_NUMBER=1
        if st != FT_OK:
            raise RuntimeError(f"FT_OpenEx({serial_str!r}) failed: status={st} (check Vivado hw_server released target)")

        self.ft.FT_ResetDevice(self.handle)
        self.ft.FT_SetUSBParameters(self.handle, ctypes.c_uint32(65536), ctypes.c_uint32(65536))
        self.ft.FT_SetChars(self.handle, ctypes.c_ubyte(0), ctypes.c_ubyte(0), ctypes.c_ubyte(0), ctypes.c_ubyte(0))
        self.ft.FT_SetTimeouts(self.handle, ctypes.c_uint32(2000), ctypes.c_uint32(2000))
        self.ft.FT_SetLatencyTimer(self.handle, ctypes.c_ubyte(1))
        self.ft.FT_SetBitMode(self.handle, ctypes.c_ubyte(0x00), ctypes.c_ubyte(0x00))
        self.ft.FT_SetBitMode(self.handle, ctypes.c_ubyte(0x00), ctypes.c_ubyte(0x02))  # MPSSE
        time.sleep(0.05)
        self.ft.FT_Purge(self.handle, ctypes.c_uint32(3))  # RX | TX

        # 初始化 MPSSE：关闭分频/自适应/3相，设置分频 (60MHz / ((1+5)*2) = 5 MHz)，配置 ADBUS JTAG 方向
        # ADBUS0=TCK(out), ADBUS1=TDI(out), ADBUS2=TDO(in), ADBUS3=TMS(out), ADBUS7=OE(out, high for Digilent/XLink)
        self.dir_low = 0x8B
        self.base_low = 0x80
        init_cmd = bytes([
            0x8A,              # Disable divide-by-5 (60 MHz master)
            0x97,              # Disable adaptive clocking
            0x8D,              # Disable 3-phase clocking
            0x86, 0x05, 0x00,  # Set TCK divisor = 5 (5 MHz)
            0x80, self.base_low | 0x08, self.dir_low,  # TCK=0, TDI=0, TMS=1, GPIOL3=1
            0x82, 0x00, 0x00,  # ACBUS all input
            0x85,              # Disable loopback
            0x87,              # Send immediate
        ])
        self._write_all(init_cmd)
        self.out_buf = bytearray()

    def _write_all(self, data: bytes):
        buf = (ctypes.c_ubyte * len(data)).from_buffer_copy(data)
        written = ctypes.c_uint32(0)
        st = self.ft.FT_Write(self.handle, buf, ctypes.c_uint32(len(data)), ctypes.byref(written))
        if st != FT_OK or written.value != len(data):
            raise RuntimeError(f"FT_Write failed: st={st}, {written.value}/{len(data)}")

    def _read_exact(self, n: int) -> bytes:
        res = bytearray()
        tmp = (ctypes.c_ubyte * n)()
        got = ctypes.c_uint32(0)
        while len(res) < n:
            rem = n - len(res)
            st = self.ft.FT_Read(self.handle, tmp, ctypes.c_uint32(rem), ctypes.byref(got))
            if st != FT_OK:
                raise RuntimeError(f"FT_Read failed: st={st}")
            if got.value > 0:
                res.extend(bytes(tmp[:got.value]))
            else:
                raise RuntimeError(f"FT_Read timeout ({len(res)}/{n})")
        return bytes(res)

    def queue_pins(self, tck: int, tms: int, tdi: int):
        val = self.base_low | (tck & 1) | ((tdi & 1) << 1) | ((tms & 1) << 3)
        self.out_buf.extend((0x80, val, self.dir_low))
        if len(self.out_buf) >= 12288:
            self.flush_writes()

    def flush_writes(self):
        if self.out_buf:
            self._write_all(bytes(self.out_buf))
            self.out_buf.clear()

    def read_tdo(self) -> bytes:
        self.out_buf.extend((0x81, 0x87))
        self._write_all(bytes(self.out_buf))
        self.out_buf.clear()
        b = self._read_exact(1)[0]
        return b"1" if (b & 0x04) else b"0"

    def close(self):
        try:
            self.flush_writes()
        except Exception:
            pass
        if self.handle:
            self.ft.FT_Close(self.handle)
            self.handle = None


def main():
    ap = argparse.ArgumentParser(description="FTD2XX MPSSE -> OpenOCD remote_bitbang bridge")
    ap.add_argument("--serial", default="19E80DA")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=9824)
    ap.add_argument("--once", action="store_true", help="Exit after one OpenOCD client disconnects")
    args = ap.parse_args()

    jtag = FtdiMpsseJtag(args.serial)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.host, args.port))
    srv.listen(1)
    print(f"[FTD2XX_RBB] Listening on {args.host}:{args.port} -> FTDI SN={args.serial}", flush=True)

    try:
        while True:
            conn, addr = srv.accept()
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            print(f"[FTD2XX_RBB] Client connected: {addr}", flush=True)
            try:
                while True:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    replies = bytearray()
                    quit_req = False
                    # 合并单次 recv 中的写-读批处理：记录每个 'R' 位置批量读取，大幅降低 USB 往返
                    pending_reads = 0
                    for ch in chunk:
                        if 48 <= ch <= 55:  # '0'..'7'
                            v = ch - 48
                            jtag.queue_pins((v >> 2) & 1, (v >> 1) & 1, v & 1)
                        elif ch == 82:  # 'R'
                            jtag.out_buf.append(0x81)
                            pending_reads += 1
                            if pending_reads >= 256 or len(jtag.out_buf) >= 12288:
                                jtag.out_buf.append(0x87)
                                jtag._write_all(bytes(jtag.out_buf))
                                jtag.out_buf.clear()
                                raw = jtag._read_exact(pending_reads)
                                for b in raw:
                                    replies.append(49 if (b & 0x04) else 48)
                                pending_reads = 0
                        elif ch == 81:  # 'Q'
                            quit_req = True
                            break
                        # 'B', 'b', 'r', 's', 't', 'u' 等复位/闪烁命令安全忽略
                    if pending_reads > 0:
                        jtag.out_buf.append(0x87)
                        jtag._write_all(bytes(jtag.out_buf))
                        jtag.out_buf.clear()
                        raw = jtag._read_exact(pending_reads)
                        for b in raw:
                            replies.append(49 if (b & 0x04) else 48)
                    else:
                        jtag.flush_writes()
                    if replies:
                        conn.sendall(replies)
                    if quit_req:
                        break
            finally:
                conn.close()
                print("[FTD2XX_RBB] Client disconnected", flush=True)
            if args.once:
                break
    finally:
        srv.close()
        jtag.close()


if __name__ == "__main__":
    main()
