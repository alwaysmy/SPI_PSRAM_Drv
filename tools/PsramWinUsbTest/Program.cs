// Native WinUSB PSRAM 8 MiB / 16 MiB continuous write/read verification tool (zero Python, zero NuGet).
// Targets dide_usb3_ip (VID=0x33AA, PID=0x0000) + psram_usb3ip_top on Artix-7 GTP.
//
// Endpoints:
//   EP1 OUT (0x01, 32-bit): Host -> PSRAM write stream (RAW_IO, overlapped async pipeline)
//   EP1 IN  (0x81, 32-bit): PSRAM -> Host read stream  (RAW_IO, overlapped async pipeline, short-read tolerant)
//   EP3 OUT (0x03, 8-bit) : Debug register address
//   EP2 IN  (0x82, 8-bit) : Debug register value
//
// Usage:
//   PsramWinUsbTest.exe [--sizes 8,16] [--rounds 1] [--chunk-kb 1024] [--pipe 16] [--no-popup]

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

class Program
{
    const byte EP_OUT32 = 0x01;
    const byte EP_IN32  = 0x81;
    const byte EP_OUT8  = 0x03;
    const byte EP_IN8   = 0x82;

    const int CHIP_BYTES = 8 * 1024 * 1024; // 8 MiB PSRAM (AW=23)

    // EP0 Vendor 0xB2 stream mask bits:
    //   bit0 = EP1 IN  (32-bit read)
    //   bit1 = EP1 OUT (32-bit write)
    //   bit2 = EP2 IN  (8-bit debug read)
    //   bit3 = EP3 OUT (8-bit debug write)
    const byte MASK_DBG_ONLY = 0x0C;
    const byte MASK_WRITE    = 0x0E; // DBG + EP1 OUT
    const byte MASK_READ     = 0x0D; // DBG + EP1 IN

    static readonly Guid GUID_DEVINTERFACE_USB_DEVICE = new Guid("a5dcbf10-6530-11d2-901f-00c04fb951ed");

    // WinUSB pipe policies (winusbio.h)
    const uint SHORT_PACKET_TERMINATE = 0x01;
    const uint PIPE_TRANSFER_TIMEOUT  = 0x03;
    const uint ALLOW_PARTIAL_READS    = 0x05;
    const uint AUTO_FLUSH             = 0x06;
    const uint RAW_IO                 = 0x07;

    const uint WAIT_OBJECT_0 = 0;
    const uint WAIT_TIMEOUT  = 0x102;
    const uint PIPE_TIMEOUT_MS = 15000;
    const uint EVENT_WAIT_MS   = 20000;

    [StructLayout(LayoutKind.Sequential)]
    struct SP_DEVICE_INTERFACE_DATA
    {
        public uint cbSize;
        public Guid InterfaceClassGuid;
        public uint Flags;
        public IntPtr Reserved;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct OVERLAPPED
    {
        public IntPtr Internal;
        public IntPtr InternalHigh;
        public uint Offset;
        public uint OffsetHigh;
        public IntPtr hEvent;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WINUSB_SETUP_PACKET
    {
        public byte RequestType;
        public byte Request;
        public ushort Value;
        public ushort Index;
        public ushort Length;
    }

    [DllImport("setupapi.dll", SetLastError = true)]
    static extern IntPtr SetupDiGetClassDevs(ref Guid classGuid, IntPtr enumerator, IntPtr hwnd, uint flags);
    [DllImport("setupapi.dll", SetLastError = true)]
    static extern bool SetupDiEnumDeviceInterfaces(IntPtr infoSet, IntPtr devInfo, ref Guid interfaceGuid, uint index, ref SP_DEVICE_INTERFACE_DATA data);
    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Auto)]
    static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr infoSet, ref SP_DEVICE_INTERFACE_DATA data, IntPtr detail, uint detailSize, out uint requiredSize, IntPtr devInfo);
    [DllImport("setupapi.dll")]
    static extern bool SetupDiDestroyDeviceInfoList(IntPtr infoSet);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Auto)]
    static extern IntPtr CreateFile(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr CreateEvent(IntPtr attr, bool manualReset, bool initialState, IntPtr name);
    [DllImport("kernel32.dll")]
    static extern bool ResetEvent(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern uint WaitForSingleObject(IntPtr h, uint ms);

    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_Initialize(IntPtr deviceHandle, out IntPtr interfaceHandle);
    [DllImport("winusb.dll")]
    static extern bool WinUsb_Free(IntPtr iface);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_WritePipe(IntPtr iface, byte pipeId, IntPtr buffer, uint len, out uint transferred, IntPtr overlapped);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_ReadPipe(IntPtr iface, byte pipeId, IntPtr buffer, uint len, out uint transferred, IntPtr overlapped);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_GetOverlappedResult(IntPtr iface, IntPtr overlapped, out uint transferred, bool wait);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_SetPipePolicy(IntPtr iface, byte pipeId, uint policyType, uint valueLength, ref uint value);
    [DllImport("winusb.dll", SetLastError = true, EntryPoint = "WinUsb_SetPipePolicy")]
    static extern bool WinUsb_SetPipePolicyBool(IntPtr iface, byte pipeId, uint policyType, uint valueLength, ref byte value);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_ControlTransfer(IntPtr iface, WINUSB_SETUP_PACKET setup, IntPtr buffer, uint bufferLength, out uint transferred, IntPtr overlapped);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_AbortPipe(IntPtr iface, byte pipeId);
    [DllImport("winusb.dll", SetLastError = true)]
    static extern bool WinUsb_ResetPipe(IntPtr iface, byte pipeId);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);

    static IntPtr g_dev = IntPtr.Zero;
    static IntPtr g_iface = IntPtr.Zero;

    static string FindDevicePath(string match)
    {
        Guid g = GUID_DEVINTERFACE_USB_DEVICE;
        IntPtr set = SetupDiGetClassDevs(ref g, IntPtr.Zero, IntPtr.Zero, 0x02 | 0x10);
        if (set == IntPtr.Zero || set == new IntPtr(-1)) return null;
        try
        {
            uint idx = 0;
            var did = new SP_DEVICE_INTERFACE_DATA { cbSize = (uint)Marshal.SizeOf<SP_DEVICE_INTERFACE_DATA>() };
            while (SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref g, idx++, ref did))
            {
                SetupDiGetDeviceInterfaceDetail(set, ref did, IntPtr.Zero, 0, out uint req, IntPtr.Zero);
                IntPtr buf = Marshal.AllocHGlobal((int)req);
                try
                {
                    Marshal.WriteInt32(buf, IntPtr.Size == 8 ? 8 : 6);
                    if (SetupDiGetDeviceInterfaceDetail(set, ref did, buf, req, out _, IntPtr.Zero))
                    {
                        string path = Marshal.PtrToStringAuto(IntPtr.Add(buf, 4));
                        if (path != null && path.ToLowerInvariant().Contains(match))
                            return path;
                    }
                }
                finally { Marshal.FreeHGlobal(buf); }
            }
        }
        finally { SetupDiDestroyDeviceInfoList(set); }
        return null;
    }

    static void SetPolicyU32(byte pipe, uint policy, uint value, string name)
    {
        uint v = value;
        if (!WinUsb_SetPipePolicy(g_iface, pipe, policy, 4, ref v))
            throw new Exception($"WinUsb_SetPipePolicy({name}, ep=0x{pipe:X2}) failed: win32={Marshal.GetLastWin32Error()}");
    }

    static void SetPolicyBool(byte pipe, uint policy, bool value, string name)
    {
        byte v = value ? (byte)1 : (byte)0;
        if (!WinUsb_SetPipePolicyBool(g_iface, pipe, policy, 1, ref v))
            throw new Exception($"WinUsb_SetPipePolicy({name}, ep=0x{pipe:X2}) failed: win32={Marshal.GetLastWin32Error()}");
    }

    static void SetStreamMask(byte mask)
    {
        var setup = new WINUSB_SETUP_PACKET
        {
            RequestType = 0x40,
            Request = 0xB2,
            Value = mask,
            Index = 0,
            Length = 0
        };
        if (!WinUsb_ControlTransfer(g_iface, setup, IntPtr.Zero, 0, out _, IntPtr.Zero))
            throw new Exception($"Vendor 0xB2(0x{mask:X2}) failed: win32={Marshal.GetLastWin32Error()}");
    }

    static byte ReadDbgReg(byte addr)
    {
        IntPtr tx = Marshal.AllocHGlobal(1);
        IntPtr rx = Marshal.AllocHGlobal(1);
        try
        {
            Marshal.WriteByte(tx, addr);
            if (!WinUsb_WritePipe(g_iface, EP_OUT8, tx, 1, out uint nw, IntPtr.Zero) || nw != 1)
                throw new Exception($"DBG write addr=0x{addr:X2} failed: win32={Marshal.GetLastWin32Error()}");
            if (!WinUsb_ReadPipe(g_iface, EP_IN8, rx, 1, out uint nr, IntPtr.Zero) || nr != 1)
                throw new Exception($"DBG read addr=0x{addr:X2} failed: win32={Marshal.GetLastWin32Error()}");
            return Marshal.ReadByte(rx);
        }
        finally
        {
            Marshal.FreeHGlobal(tx);
            Marshal.FreeHGlobal(rx);
        }
    }

    static uint ReadDbgU24(byte baseAddr)
    {
        uint b0 = ReadDbgReg(baseAddr);
        uint b1 = ReadDbgReg((byte)(baseAddr + 1));
        uint b2 = ReadDbgReg((byte)(baseAddr + 2));
        return b0 | (b1 << 8) | (b2 << 16);
    }

    static void FillPattern(byte[] buf, uint seed)
    {
        uint s = seed ^ 0xA55A3C1Fu;
        int nWords = buf.Length / 4;
        for (int i = 0; i < nWords; i++)
        {
            s ^= s << 13;
            s ^= s >> 17;
            s ^= s << 5;
            uint w = s ^ (uint)(i * 0x9E3779B9u);
            int o = i * 4;
            buf[o + 0] = (byte)(w & 0xFF);
            buf[o + 1] = (byte)((w >> 8) & 0xFF);
            buf[o + 2] = (byte)((w >> 16) & 0xFF);
            buf[o + 3] = (byte)((w >> 24) & 0xFF);
        }
    }

    static void AsyncBulkWrite(byte[] data, int chunkBytes, int pipeDepth)
    {
        int total = data.Length;
        int ovSize = Marshal.SizeOf<OVERLAPPED>();
        IntPtr ovMem = Marshal.AllocHGlobal(ovSize * pipeDepth);
        IntPtr[] evts = new IntPtr[pipeDepth];
        bool[] inFlight = new bool[pipeDepth];
        uint[] expectedLen = new uint[pipeDepth];
        GCHandle pin = GCHandle.Alloc(data, GCHandleType.Pinned);

        try
        {
            IntPtr basePtr = pin.AddrOfPinnedObject();
            for (int i = 0; i < pipeDepth; i++)
                evts[i] = CreateEvent(IntPtr.Zero, true, false, IntPtr.Zero);

            int submitOff = 0;
            int head = 0, tail = 0, active = 0;
            long completed = 0;

            while (completed < total)
            {
                while (active < pipeDepth && submitOff < total)
                {
                    int slot = tail % pipeDepth;
                    uint len = (uint)Math.Min(chunkBytes, total - submitOff);
                    IntPtr ovPtr = IntPtr.Add(ovMem, slot * ovSize);
                    ResetEvent(evts[slot]);
                    var ov = new OVERLAPPED { hEvent = evts[slot] };
                    Marshal.StructureToPtr(ov, ovPtr, false);

                    bool ok = WinUsb_WritePipe(g_iface, EP_OUT32, IntPtr.Add(basePtr, submitOff), len, out _, ovPtr);
                    if (!ok)
                    {
                        int err = Marshal.GetLastWin32Error();
                        if (err != 997) // ERROR_IO_PENDING
                            throw new Exception($"WinUsb_WritePipe submit failed at off={submitOff}: win32={err}");
                    }
                    inFlight[slot] = true;
                    expectedLen[slot] = len;
                    submitOff += (int)len;
                    tail++;
                    active++;
                }

                int hSlot = head % pipeDepth;
                IntPtr hOvPtr = IntPtr.Add(ovMem, hSlot * ovSize);
                uint w = WaitForSingleObject(evts[hSlot], EVENT_WAIT_MS);
                if (w != WAIT_OBJECT_0)
                    throw new Exception($"Write wait failed/timeout (w=0x{w:X}) after {completed}/{total} B");
                if (!WinUsb_GetOverlappedResult(g_iface, hOvPtr, out uint done, false))
                    throw new Exception($"Write GetOverlappedResult failed: win32={Marshal.GetLastWin32Error()} after {completed}/{total} B");
                if (done != expectedLen[hSlot])
                    throw new Exception($"Short write: got {done}, expected {expectedLen[hSlot]} at {completed}/{total} B");

                inFlight[hSlot] = false;
                completed += done;
                head++;
                active--;
            }
        }
        catch
        {
            WinUsb_AbortPipe(g_iface, EP_OUT32);
            throw;
        }
        finally
        {
            for (int i = 0; i < pipeDepth; i++)
                if (evts[i] != IntPtr.Zero) CloseHandle(evts[i]);
            Marshal.FreeHGlobal(ovMem);
            pin.Free();
        }
    }

    static byte[] AsyncBulkRead(int totalBytes, int chunkBytes, int pipeDepth, out int completedUrbs, out int shortUrbs)
    {
        byte[] result = new byte[totalBytes];
        int ovSize = Marshal.SizeOf<OVERLAPPED>();
        IntPtr ovMem = Marshal.AllocHGlobal(ovSize * pipeDepth);
        IntPtr[] evts = new IntPtr[pipeDepth];
        byte[][] bufs = new byte[pipeDepth][];
        GCHandle[] pins = new GCHandle[pipeDepth];
        bool[] inFlight = new bool[pipeDepth];

        completedUrbs = 0;
        shortUrbs = 0;
        int gotBytes = 0;

        try
        {
            for (int i = 0; i < pipeDepth; i++)
            {
                evts[i] = CreateEvent(IntPtr.Zero, true, false, IntPtr.Zero);
                bufs[i] = new byte[chunkBytes];
                pins[i] = GCHandle.Alloc(bufs[i], GCHandleType.Pinned);
            }

            // Prime pipeline with up to pipeDepth async reads (never over-submit past totalBytes)
            int head = 0, tail = 0, active = 0;
            long submittedBytes = 0;
            for (int i = 0; i < pipeDepth && submittedBytes < totalBytes; i++)
            {
                int slot = tail % pipeDepth;
                IntPtr ovPtr = IntPtr.Add(ovMem, slot * ovSize);
                uint reqLen = (uint)Math.Min((long)chunkBytes, totalBytes - submittedBytes);
                ResetEvent(evts[slot]);
                Marshal.StructureToPtr(new OVERLAPPED { hEvent = evts[slot] }, ovPtr, false);
                bool ok = WinUsb_ReadPipe(g_iface, EP_IN32, pins[slot].AddrOfPinnedObject(), reqLen, out _, ovPtr);
                if (!ok && Marshal.GetLastWin32Error() != 997)
                    throw new Exception($"WinUsb_ReadPipe prime failed: win32={Marshal.GetLastWin32Error()}");
                inFlight[slot] = true;
                submittedBytes += reqLen;
                tail++;
                active++;
            }

            while (gotBytes < totalBytes)
            {
                int hSlot = head % pipeDepth;
                IntPtr hOvPtr = IntPtr.Add(ovMem, hSlot * ovSize);
                uint w = WaitForSingleObject(evts[hSlot], EVENT_WAIT_MS);
                if (w != WAIT_OBJECT_0)
                    throw new Exception($"Read wait failed/timeout (w=0x{w:X}) at {gotBytes}/{totalBytes} B");
                if (!WinUsb_GetOverlappedResult(g_iface, hOvPtr, out uint done, false))
                    throw new Exception($"Read GetOverlappedResult failed: win32={Marshal.GetLastWin32Error()} at {gotBytes}/{totalBytes} B");

                inFlight[hSlot] = false;
                active--;
                head++;
                completedUrbs++;
                if (done < (uint)chunkBytes) shortUrbs++;

                int copyLen = (int)Math.Min((long)done, totalBytes - gotBytes);
                if (copyLen > 0)
                {
                    Buffer.BlockCopy(bufs[hSlot], 0, result, gotBytes, copyLen);
                    gotBytes += copyLen;
                }

                // Re-submit while more bytes are needed (accounting for short packets if any)
                long remaining = totalBytes - gotBytes;
                long inFlightCap = (long)active * chunkBytes;
                if (gotBytes < totalBytes && (submittedBytes < totalBytes || inFlightCap < remaining))
                {
                    int slot = tail % pipeDepth;
                    IntPtr ovPtr = IntPtr.Add(ovMem, slot * ovSize);
                    uint reqLen = (uint)Math.Min((long)chunkBytes, Math.Max(1L, totalBytes - submittedBytes));
                    if (submittedBytes >= totalBytes) reqLen = (uint)chunkBytes;
                    ResetEvent(evts[slot]);
                    Marshal.StructureToPtr(new OVERLAPPED { hEvent = evts[slot] }, ovPtr, false);
                    bool ok = WinUsb_ReadPipe(g_iface, EP_IN32, pins[slot].AddrOfPinnedObject(), reqLen, out _, ovPtr);
                    if (!ok && Marshal.GetLastWin32Error() != 997)
                        throw new Exception($"WinUsb_ReadPipe resubmit failed: win32={Marshal.GetLastWin32Error()}");
                    inFlight[slot] = true;
                    submittedBytes += reqLen;
                    tail++;
                    active++;
                }
            }

            // Cancel remaining in-flight read URBs only if any are still active
            if (active > 0)
            {
                WinUsb_AbortPipe(g_iface, EP_IN32);
                for (int i = 0; i < pipeDepth; i++)
                {
                    if (inFlight[i])
                    {
                        WaitForSingleObject(evts[i], 2000);
                        inFlight[i] = false;
                    }
                }
            }
            return result;
        }
        catch
        {
            WinUsb_AbortPipe(g_iface, EP_IN32);
            throw;
        }
        finally
        {
            for (int i = 0; i < pipeDepth; i++)
            {
                if (pins[i].IsAllocated) pins[i].Free();
                if (evts[i] != IntPtr.Zero) CloseHandle(evts[i]);
            }
            Marshal.FreeHGlobal(ovMem);
        }
    }

    static uint ReadDbgU32(byte baseAddr)
    {
        uint b0 = ReadDbgReg(baseAddr);
        uint b1 = ReadDbgReg((byte)(baseAddr + 1));
        uint b2 = ReadDbgReg((byte)(baseAddr + 2));
        uint b3 = ReadDbgReg((byte)(baseAddr + 3));
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
    }

    static void WaitWriteDrain(uint startWren, uint expectedWords)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 1000)
        {
            uint curWren = ReadDbgU32(0x40);
            uint gotWords = curWren - startWren;
            byte wocc = ReadDbgReg(0x14);
            byte wstat = ReadDbgReg(0x15); // {5'b0, pushing, wrestart, wr_busy}
            if (gotWords >= expectedWords && wocc == 0 && (wstat & 0x07) == 0)
                return;
            Thread.Sleep(1);
        }
        uint finalWren = ReadDbgU32(0x40) - startWren;
        uint wptr = ReadDbgU24(0x10);
        Console.WriteLine($"[WARN] Write drain timeout: words={finalWren}/{expectedWords} wptr=0x{wptr:X6} wocc={ReadDbgReg(0x14)} wstat=0x{ReadDbgReg(0x15):X2}");
    }

    static int DrainInPipe()
    {
        // Drain any residual packets already committed in USB3 EP1 IN buffer after MASK_READ=0
        // Read 1024 B (1 USB3 SuperSpeed MPS) per call so full 1024 B packets complete immediately
        // instead of stalling a 16 KB RAW_IO URB into a mid-transfer timeout!
        SetPolicyU32(EP_IN32, PIPE_TRANSFER_TIMEOUT, 30, "DRAIN_TIMEOUT");
        IntPtr buf = Marshal.AllocHGlobal(1024);
        int drained = 0;
        try
        {
            while (true)
            {
                if (!WinUsb_ReadPipe(g_iface, EP_IN32, buf, 1024, out uint got, IntPtr.Zero))
                {
                    WinUsb_AbortPipe(g_iface, EP_IN32);
                    WinUsb_ResetPipe(g_iface, EP_IN32);
                    break;
                }
                if (got == 0) break;
                drained += (int)got;
                if (drained > 256 * 1024) break;
            }
        }
        finally
        {
            Marshal.FreeHGlobal(buf);
            SetPolicyU32(EP_IN32, PIPE_TRANSFER_TIMEOUT, PIPE_TIMEOUT_MS, "PIPE_TRANSFER_TIMEOUT");
        }
        return drained;
    }

    static int VerifyData(byte[] written, byte[] readBack)
    {
        int size = readBack.Length;
        int baseOff = (written.Length > CHIP_BYTES) ? (written.Length - CHIP_BYTES) : 0;
        int mismatches = 0;
        for (int i = 0; i < size; i++)
        {
            byte exp = (written.Length > CHIP_BYTES) ? written[baseOff + (i % CHIP_BYTES)] : written[i];
            if (readBack[i] != exp)
            {
                if (mismatches < 8)
                    Console.WriteLine($"  MISMATCH @0x{i:X7}: got=0x{readBack[i]:X2} exp=0x{exp:X2}");
                mismatches++;
            }
        }
        if (mismatches > 0)
        {
            // Check if expected byte[0..7] appears shifted in readBack (stale IN buffer diagnostic)
            byte e0 = written[baseOff + 0], e1 = written[baseOff + 1], e2 = written[baseOff + 2], e3 = written[baseOff + 3];
            byte e4 = written[baseOff + 4], e5 = written[baseOff + 5], e6 = written[baseOff + 6], e7 = written[baseOff + 7];
            for (int off = 1; off < Math.Min(size - 8, 65536); off++)
            {
                if (readBack[off] == e0 && readBack[off+1] == e1 && readBack[off+2] == e2 && readBack[off+3] == e3 &&
                    readBack[off+4] == e4 && readBack[off+5] == e5 && readBack[off+6] == e6 && readBack[off+7] == e7)
                {
                    Console.WriteLine($"  [DIAG] Expected start pattern found in readBack at offset +0x{off:X} ({off} bytes)!");
                    break;
                }
            }
        }
        return mismatches;
    }

    static int Main(string[] args)
    {
        var sizesMiB = new List<int> { 8, 16 };
        int rounds = 1;
        int chunkKB = 1024;
        int pipeDepth = 16;
        bool popup = true;
        string devMatch = "";

        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--sizes" && i + 1 < args.Length)
            {
                sizesMiB.Clear();
                foreach (var s in args[++i].Split(',', StringSplitOptions.RemoveEmptyEntries))
                    sizesMiB.Add(int.Parse(s.Trim()));
            }
            else if (args[i] == "--rounds" && i + 1 < args.Length) rounds = int.Parse(args[++i]);
            else if (args[i] == "--chunk-kb" && i + 1 < args.Length) chunkKB = int.Parse(args[++i]);
            else if (args[i] == "--pipe" && i + 1 < args.Length) pipeDepth = int.Parse(args[++i]);
            else if (args[i] == "--match" && i + 1 < args.Length) devMatch = args[++i].ToLowerInvariant();
            else if (args[i] == "--no-popup") popup = false;
        }

        var summary = new StringBuilder();
        bool allPass = true;

        try
        {
            string devPath = string.IsNullOrEmpty(devMatch)
                ? FindDevicePath("vid_33aa&pid_0000")
                : FindDevicePath(devMatch);
            if (devPath == null)
                throw new Exception($"USB3 device (match='{(string.IsNullOrEmpty(devMatch) ? "vid_33aa&pid_0000" : devMatch)}') not found (check cable/bitstream/WinUSB).");

            Console.WriteLine($"Device: {devPath}");
            g_dev = CreateFile(devPath, 0xC0000000u, 0x03u, IntPtr.Zero, 3u, 0x40000000u, IntPtr.Zero);
            if (g_dev == IntPtr.Zero || g_dev == new IntPtr(-1))
                throw new Exception($"CreateFile failed: win32={Marshal.GetLastWin32Error()}");
            if (!WinUsb_Initialize(g_dev, out g_iface))
                throw new Exception($"WinUsb_Initialize failed: win32={Marshal.GetLastWin32Error()}");

            // Configure bulk pipes
            foreach (byte ep in new[] { EP_OUT32, EP_IN32 })
            {
                WinUsb_ResetPipe(g_iface, ep);
                SetPolicyU32(ep, PIPE_TRANSFER_TIMEOUT, PIPE_TIMEOUT_MS, "PIPE_TRANSFER_TIMEOUT");
                SetPolicyBool(ep, SHORT_PACKET_TERMINATE, false, "SHORT_PACKET_TERMINATE");
                SetPolicyBool(ep, ALLOW_PARTIAL_READS, false, "ALLOW_PARTIAL_READS");
                SetPolicyBool(ep, AUTO_FLUSH, false, "AUTO_FLUSH");
                SetPolicyBool(ep, RAW_IO, true, "RAW_IO");
            }
            foreach (byte ep in new[] { EP_OUT8, EP_IN8 })
            {
                WinUsb_ResetPipe(g_iface, ep);
                SetPolicyU32(ep, PIPE_TRANSFER_TIMEOUT, 3000, "DBG_TIMEOUT");
            }

            // Enable debug channel first & inspect FPGA status
            SetStreamMask(MASK_DBG_ONLY);
            Thread.Sleep(20);
            byte magic = ReadDbgReg(0x00);
            byte tst   = ReadDbgReg(0x01);
            byte dinfo = ReadDbgReg(0x02);
            byte flags = ReadDbgReg(0x03);
            byte mfid  = ReadDbgReg(0x04);
            byte kgd   = ReadDbgReg(0x05);
            byte ltssm = ReadDbgReg(0x30);
            Console.WriteLine($"FPGA DBG: magic=0x{magic:X2} (exp 0xA6) tst={tst} (6=PASS) dbg_info=0x{dinfo:X2} flags=0x{flags:X2} ID={mfid:X2}:{kgd:X2} LTSSM={ltssm}");
            if (magic != 0xA6 || tst != 6)
                throw new Exception($"FPGA self-test/magic check failed: magic=0x{magic:X2} tst={tst}");

            int chunkBytes = chunkKB * 1024;
            for (int r = 0; r < rounds; r++)
            {
                foreach (int szMiB in sizesMiB)
                {
                    int totalBytes = szMiB * 1024 * 1024;
                    byte[] txBuf = new byte[totalBytes];
                    FillPattern(txBuf, (uint)(0x1000 + r * 31 + szMiB));

                    // 1. Reset session -> Write
                    SetStreamMask(MASK_DBG_ONLY);
                    Thread.Sleep(5);
                    uint startWren = ReadDbgU32(0x40);
                    SetStreamMask(MASK_WRITE);

                    var swW = Stopwatch.StartNew();
                    AsyncBulkWrite(txBuf, chunkBytes, pipeDepth);
                    // Wait for FPGA EP1 OUT 16KB FIFO + bridge + PSRAM to fully drain BEFORE closing EP1 OUT!
                    WaitWriteDrain(startWren, (uint)(totalBytes / 4));
                    swW.Stop();

                    // 2. Close write session
                    SetStreamMask(MASK_DBG_ONLY);
                    Thread.Sleep(2);
                    DrainInPipe();

                    // 3. Open read -> Async bulk readback
                    SetStreamMask(MASK_READ);

                    var swR = Stopwatch.StartNew();
                    byte[] rxBuf = AsyncBulkRead(totalBytes, Math.Min(chunkBytes, 256 * 1024), pipeDepth, out int urbs, out int shortUrbs);
                    swR.Stop();

                    SetStreamMask(MASK_DBG_ONLY);
                    Thread.Sleep(2);
                    DrainInPipe();

                    int errs = VerifyData(txBuf, rxBuf);
                    double wMBs = totalBytes / swW.Elapsed.TotalSeconds / 1e6;
                    double rMBs = totalBytes / swR.Elapsed.TotalSeconds / 1e6;
                    string line = $"[Round {r + 1}/{rounds}] {szMiB} MiB: {(errs == 0 ? "PASS" : $"FAIL({errs} errs)")} | WR {wMBs:F2} MB/s ({swW.ElapsedMilliseconds} ms) | RD {rMBs:F2} MB/s ({swR.ElapsedMilliseconds} ms, urbs={urbs}, short={shortUrbs})";
                    Console.WriteLine(line);
                    summary.AppendLine(line);
                    if (errs != 0) allPass = false;
                }
            }
        }
        catch (Exception ex)
        {
            allPass = false;
            string errLine = $"EXCEPTION: {ex.Message}";
            Console.WriteLine(errLine);
            summary.AppendLine(errLine);
        }
        finally
        {
            if (g_iface != IntPtr.Zero) { WinUsb_Free(g_iface); g_iface = IntPtr.Zero; }
            if (g_dev != IntPtr.Zero && g_dev != new IntPtr(-1)) { CloseHandle(g_dev); g_dev = IntPtr.Zero; }
        }

        string verdict = allPass ? "ALL PASS" : "FAILED";
        Console.WriteLine($"==== PSRAM WINUSB TEST {verdict} ====");

        if (popup)
        {
            uint flags = 0x00000000u | (allPass ? 0x00000040u : 0x00000010u) | 0x00040000u; // MB_OK | ICON | TOPMOST
            MessageBoxW(IntPtr.Zero, summary.ToString(), $"PSRAM WinUSB Test - {verdict}", flags);
        }
        return allPass ? 0 : 1;
    }
}
