//=============================================================================================
// pipe3_if.sv : PIPE3 (USB3 5GT/s) 接口（VIP-lite 契约）
//
// 信号名/宽度对齐 Synopsys USB SVT VIP V-2023.12 的 svt_usb_pipe3_dut_mac_if.svi /
// svt_usb_pipe3_dut_phy_if.svi（见 doc/15 §4 接口契约）。所有信号为 logic，方向由连接角色
// （link / PHY 模型）决定；不使用 modport，便于同一接口在 TB 中双向对接。
//
// 角色约定：
//   · link 侧驱动：TxData/TxDataK/TxElecIdle/TxDetectRxLoopback/TxCompliance/TxOnesZeros/
//                  TxDeemph/TxMargin/TxSwing/ElasticityBufferMode/RxPolarity/RxEqTraining/
//                  Reset_n/PowerDown/PhyMode/Rate/DataBusWidth
//   · PHY  侧驱动：RxData/RxDataK/RxValid/RxElecIdle/RxStatus/RxTermination/PhyStatus/PowerPresent
//   · 时钟：PCLK（PIPE3 为 250MHz；lite 模型由 TB 提供，PHY 以此采样）
//=============================================================================================
`include "pipe3_defs.svh"

interface pipe3_if;

    // ---- 发送数据（link -> PHY）----
    logic [`PIPE3_DATA_W-1:0]  TxData;
    logic [`PIPE3_K_W-1:0]     TxDataK;

    // ---- 接收数据（PHY -> link）----
    logic [`PIPE3_DATA_W-1:0]  RxData;
    logic [`PIPE3_K_W-1:0]     RxDataK;

    // ---- 命令/控制（link -> PHY）----
    logic [`PIPE3_PHYMODE_W-1:0]     PhyMode;
    logic                            ElasticityBufferMode;
    logic                            TxDetectRxLoopback;
    logic                            TxElecIdle;
    logic                            TxCompliance;
    logic                            TxOnesZeros;
    logic                            RxPolarity;
    logic                            RxEqTraining;
    logic                            Reset_n;
    logic [`PIPE3_POWERDOWN_W-1:0]   PowerDown;
    logic                            Rate;
    logic [`PIPE3_TXDEEMPH_W-1:0]    TxDeemph;
    logic [`PIPE3_TXMARGIN_W-1:0]    TxMargin;
    logic                            TxSwing;
    logic                            RxTermination;

    // ---- 状态（PHY -> link）----
    logic                            RxValid;
    logic                            PhyStatus;
    logic                            RxElecIdle;
    logic [`PIPE3_RXSTATUS_W-1:0]    RxStatus;
    logic                            PowerPresent;

    // ---- 时钟/宽度 ----
    logic                            PCLK;
    logic [`PIPE3_DATABUSWIDTH_W-1:0] DataBusWidth;

    // 调试观察口（lite 模型使用，非 PIPE3 标准信号；接 VIP 时可忽略）
    logic [`PIPE3_DATA_W-1:0]   dbg_tx_words;
    logic [`PIPE3_DATA_W-1:0]   dbg_rx_words;
    logic [31:0]                dbg_errs;

endinterface
