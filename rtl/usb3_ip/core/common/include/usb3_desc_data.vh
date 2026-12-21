// Generated descriptor content for usb3_app_ctrl_xfer.v (32-bit words, byte 0 in [7:0]).
// Device: 18 B, bDeviceClass 0xFF (vendor), VID/PID 0x33AA/0x0000, bMaxPacketSize0 512.
// Config: 70 B, one interface, four bulk endpoints: 0x81/0x01/0x82/0x03 bMaxBurst 15.
// This file replaces the vendor $readmemh of ../../prj/src/.../descriptors/*.dat so that
// synthesis and simulation do not depend on the tool working directory.
initial begin
   // device 18B bDeviceClass=FF
   device_descriptor_mem[0] = 32'h03200112;
   device_descriptor_mem[1] = 32'h090000ff;
   device_descriptor_mem[2] = 32'h000033aa;
   device_descriptor_mem[3] = 32'h02010000;
   device_descriptor_mem[4] = 32'h00000100;

   // config 70B 1if 4bulk EP1 bits/EP2/EP3 burst1
   configuration_descriptor_mem[0] = 32'h00460209;
   configuration_descriptor_mem[1] = 32'hc0000101;
   configuration_descriptor_mem[2] = 32'h00040900;
   configuration_descriptor_mem[3] = 32'h00ff0400;
   configuration_descriptor_mem[4] = 32'h05070000;
   configuration_descriptor_mem[5] = 32'h04000281;
   configuration_descriptor_mem[6] = 32'h0f300600;
   configuration_descriptor_mem[7] = 32'h07000000;
   configuration_descriptor_mem[8] = 32'h00020105;
   configuration_descriptor_mem[9] = 32'h30060004;
   configuration_descriptor_mem[10] = 32'h0000000f;
   configuration_descriptor_mem[11] = 32'h02820507;
   configuration_descriptor_mem[12] = 32'h06000400;
   configuration_descriptor_mem[13] = 32'h00000f30;
   configuration_descriptor_mem[14] = 32'h03050700;
   configuration_descriptor_mem[15] = 32'h00040002;
   configuration_descriptor_mem[16] = 32'h000f3006;
   configuration_descriptor_mem[17] = 32'h00000000;

   // BOS 22B
   bos_descriptor_mem[0] = 32'h00160f05;
   bos_descriptor_mem[1] = 32'h02100702;
   bos_descriptor_mem[2] = 32'h00000002;
   bos_descriptor_mem[3] = 32'h0003100a;
   bos_descriptor_mem[4] = 32'h0003000e;
   bos_descriptor_mem[5] = 32'h00000000;

   // string0 4B
   string0_descriptor_mem[0] = 32'h04090304;
   string0_descriptor_mem[1] = 32'h00000000;

   // string1 12B Gowin
   string1_descriptor_mem[0] = 32'h0047030c;
   string1_descriptor_mem[1] = 32'h0077006f;
   string1_descriptor_mem[2] = 32'h006e0069;
   string1_descriptor_mem[3] = 32'h00000000;

   // string2 16B FPGAUSB
   string2_descriptor_mem[0] = 32'h00460310;
   string2_descriptor_mem[1] = 32'h00470050;
   string2_descriptor_mem[2] = 32'h00550041;
   string2_descriptor_mem[3] = 32'h00420053;
   string2_descriptor_mem[4] = 32'h00000000;

   // MSFT100 18B bVendorCode=EE
   stringMSFT_descriptor_mem[0] = 32'h004d0312;
   stringMSFT_descriptor_mem[1] = 32'h00460053;
   stringMSFT_descriptor_mem[2] = 32'h00310054;
   stringMSFT_descriptor_mem[3] = 32'h00300030;
   stringMSFT_descriptor_mem[4] = 32'h000000ee;

   // WCID WINUSB 40B
   compatibleID_descriptor_mem[0] = 32'h00000028;
   // wIndex must equal the host's MS OS 1.0 GET_MS_DESCRIPTOR request index 0x0004
   // (Windows validates it and tears down the link on mismatch; Linux never sends
   // this request). Was 0x0001 -> Windows enumeration failure. Board-proven on
   // Trenz TE0714 XC7A35T CSG325 with a real PC Windows xHCI host (33AA:0000 SS).
   compatibleID_descriptor_mem[1] = 32'h00040100;
   compatibleID_descriptor_mem[2] = 32'h00000001;
   compatibleID_descriptor_mem[3] = 32'h00000000;
   compatibleID_descriptor_mem[4] = 32'h49570000;
   compatibleID_descriptor_mem[5] = 32'h4253554e;
   compatibleID_descriptor_mem[6] = 32'h00000000;
   compatibleID_descriptor_mem[7] = 32'h00000000;
   compatibleID_descriptor_mem[8] = 32'h00000000;
   compatibleID_descriptor_mem[9] = 32'h00000000;
   compatibleID_descriptor_mem[10] = 32'h00000000;

end
