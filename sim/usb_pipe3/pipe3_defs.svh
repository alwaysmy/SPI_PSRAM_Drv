//=============================================================================================
// pipe3_defs.svh : PIPE3 (USB3 5GT/s PIPE) 接口宽度/枚举，与 Synopsys USB SVT VIP
//                  V-2023.12 的 svt_usb_pipe3_dut_mac_if.svi 契约对齐（信号同名同宽）。
// 用途：PIPE3 VIP-lite（前置扦插件）——在 ModelSim 等支持 SystemVerilog 的仿真器上
//       做 PIPE3 接口契约级验证；未来接 Synopsys VIP 或自研 USB3 PHY/link 时可直接平移。
//=============================================================================================
`ifndef PIPE3_DEFS_SVH
`define PIPE3_DEFS_SVH

// ---- 数据/控制宽度（PIPE3 规范；32bit=4 symbols，K 码每 symbol 1bit）----
`define PIPE3_DATA_W          32
`define PIPE3_K_W             4
`define PIPE3_PHYMODE_W       4
`define PIPE3_POWERDOWN_W     4
`define PIPE3_RXSTATUS_W      4
`define PIPE3_TXDEEMPH_W      2
`define PIPE3_TXMARGIN_W      3
`define PIPE3_DATABUSWIDTH_W  2

// ---- PhyMode / PowerDown 编码（PIPE3：P0..P3）----
`define PIPE3_P0              4'b0000
`define PIPE3_P1              4'b0001
`define PIPE3_P2              4'b0010
`define PIPE3_P3              4'b0011

// ---- RxStatus 编码 ----
`define PIPE3_RXSTATUS_RECEIVED 4'b0000
`define PIPE3_RXSTATUS_DETECTED 4'b0001
`define PIPE3_RXSTATUS_IDLE     4'b0010
`define PIPE3_RXSTATUS_NOT_IDLE 4'b0011

// ---- Rate ----
`define PIPE3_RATE_25GT      1'b0
`define PIPE3_RATE_5GT       1'b1

// ---- DataBusWidth ----
`define PIPE3_DBW_32         2'b00
`define PIPE3_DBW_16         2'b01
`define PIPE3_DBW_8          2'b10

`endif
