//=============================================================================================
// pipe3_phy_lite.sv : PIPE3 PHY 侧行为模型（VIP-lite 前置扦插件）
//
// 用途：在没有 Synopsys VIP/PHY RTL 时，给 PIPE3 link/控制器 DUT 提供一个可综合风格的
//       PHY 行为对端，做接口契约级验证（复位、P0..P3 电源态、RxElecIdle/RxStatus/PhyStatus、
//       receiver detection、loopback、Rate/DataBusWidth 检查）。
//
// 行为（lite，非 8b/10b、非 LTSSM 全流程）：
//   · Reset_n=0：RxElecIdle=1 / RxValid=0 / RxStatus=IDLE 复位态，PhyStatus 打一拍脉冲
//   · P0（PhyMode=0, PowerDown=0）：正常；Tx 活动（TxElecIdle=0）时 RxElecIdle=0
//   · P1..P3：低功耗，RxElecIdle=1；此时 TxElecIdle 必须为 1（否则计错误）
//   · TxDetectRxLoopback（P0）：先回 RxStatus=DETECTED 一拍，随后进入 loopback：
//       TxData/TxDataK 延迟 1 拍回环到 RxData/RxDataK，RxValid 跟随发送活动
//   · PhyStatus：PhyMode/PowerDown/Rate/Reset_n/RxElecIdle 变化时打一拍脉冲
//   · PowerPresent 恒 1；DataBusWidth 只支持 32/16/8 bit（3 报错）
//   · 错误检查写入 dbg_errs（事件型，含时间戳打印）
//=============================================================================================
`include "pipe3_defs.svh"

module pipe3_phy_lite (
    pipe3_if phy
);
    //------------------------------------------------------------------ 内部状态
    typedef enum logic [2:0] {
        ST_RST      = 3'd0,
        ST_P0       = 3'd1,
        ST_LOWPWR   = 3'd2,
        ST_DETECT   = 3'd3,
        ST_LOOPBACK = 3'd4
    } phy_state_e;

    phy_state_e state;
    logic [31:0] err_cnt;
    logic [2:0]  detect_cnt;
    logic [31:0] tx_words, rx_words;
    logic        prev_phymode_chg, prev_rate_chg, prev_rxidle;
    logic        status_pulse, prev_reset;

    // 延迟 1 拍的 loopback 数据
    logic [`PIPE3_DATA_W-1:0] lb_data;
    logic [`PIPE3_K_W-1:0]    lb_k;
    logic                     lb_valid;

    //------------------------------------------------------------------ 采样 link 侧（PCLK 上升沿）
    always @(posedge phy.PCLK) begin
        if (!phy.Reset_n) begin
            state        <= ST_RST;
            detect_cnt   <= 3'd0;
            lb_valid     <= 1'b0;
            rx_words     <= 32'd0;
        end else begin
            // PhyStatus 变化检测（posedge 采样，negedge 输出 1 拍脉冲）
            status_pulse     <= (phy.PhyMode != prev_phymode_chg) || (phy.Rate != prev_rate_chg) ||
                                (phy.Reset_n != prev_reset);
            prev_phymode_chg <= phy.PhyMode;
            prev_rate_chg    <= phy.Rate;
            prev_reset       <= phy.Reset_n;
            // 错误检查 ------------------------------------------------------------
            if ((phy.PhyMode != `PIPE3_P0) && (phy.PhyMode != `PIPE3_P1) &&
                (phy.PhyMode != `PIPE3_P2) && (phy.PhyMode != `PIPE3_P3)) begin
                error($sformatf("illegal PhyMode=0x%0h", phy.PhyMode));
            end
            if ((phy.PowerDown != `PIPE3_P0) && (phy.PowerDown != `PIPE3_P1) &&
                (phy.PowerDown != `PIPE3_P2) && (phy.PowerDown != `PIPE3_P3)) begin
                error($sformatf("illegal PowerDown=0x%0h", phy.PowerDown));
            end
            if ((phy.PhyMode == `PIPE3_P1) || (phy.PhyMode == `PIPE3_P2) ||
                (phy.PhyMode == `PIPE3_P3)) begin
                if (!phy.TxElecIdle) error($sformatf("TxElecIdle=0 during low-power PhyMode=0x%0h", phy.PhyMode));
            end
            if (phy.TxDetectRxLoopback && (phy.PhyMode != `PIPE3_P0))
                error($sformatf("TxDetectRxLoopback asserted outside P0 (PhyMode=0x%0h)", phy.PhyMode));
            if (phy.TxCompliance && phy.TxOnesZeros)
                error("TxCompliance and TxOnesZeros asserted together");
            if (phy.DataBusWidth == 2'b11)
                error("illegal DataBusWidth=3");
            if (phy.Rate > 1'b1) error($sformatf("illegal Rate=%b", phy.Rate));

            // 状态机 --------------------------------------------------------------
            case (state)
                ST_RST: begin
                    if (phy.Reset_n) state <= ST_P0;
                end
                ST_P0: begin
                    if ((phy.PhyMode == `PIPE3_P1) || (phy.PhyMode == `PIPE3_P2) ||
                        (phy.PhyMode == `PIPE3_P3))
                        state <= ST_LOWPWR;
                    else if (phy.TxDetectRxLoopback) begin
                        state      <= ST_DETECT;
                        detect_cnt <= 3'd0;
                    end else if (!phy.TxElecIdle) begin
                        tx_words <= tx_words + 32'd1;      // 统计发送字
                    end
                end
                ST_LOWPWR: begin
                    if (phy.PhyMode == `PIPE3_P0) state <= ST_P0;
                end
                ST_DETECT: begin
                    detect_cnt <= detect_cnt + 3'd1;
                    if (detect_cnt >= 3'd2) state <= ST_LOOPBACK;   // 3 拍后回 loopback
                end
                ST_LOOPBACK: begin
                    // 1 拍延迟回环
                    lb_data  <= phy.TxData;
                    lb_k     <= phy.TxDataK;
                    lb_valid <= !phy.TxElecIdle;
                    if (phy.TxElecIdle) rx_words <= rx_words; // 保持
                    else                rx_words <= rx_words + 32'd1;
                    if (!phy.TxDetectRxLoopback) state <= ST_P0;    // link 撤销检测/回环
                end
                default: state <= ST_RST;
            endcase
        end
    end

    //------------------------------------------------------------------ 驱动 PHY 侧（PCLK 下降沿）
    logic phy_status_d;
    always @(negedge phy.PCLK) begin
        // 复位态
        if (!phy.Reset_n) begin
            phy.RxData     <= {`PIPE3_DATA_W{1'b0}};
            phy.RxDataK    <= {`PIPE3_K_W{1'b0}};
            phy.RxValid    <= 1'b0;
            phy.RxElecIdle <= 1'b1;
            phy.RxStatus   <= `PIPE3_RXSTATUS_IDLE;
            phy.RxTermination <= 1'b0;
            phy.PowerPresent  <= 1'b1;
            phy.PhyStatus  <= 1'b1;                    // 复位状态变化脉冲
            phy_status_d   <= 1'b1;
        end else begin
            case (state)
                ST_DETECT: begin
                    phy.RxElecIdle <= 1'b1;
                    phy.RxStatus   <= `PIPE3_RXSTATUS_DETECTED;
                    phy.RxValid    <= 1'b0;
                end
                ST_LOOPBACK: begin
                    phy.RxData     <= lb_data;
                    phy.RxDataK    <= lb_k;
                    phy.RxValid    <= lb_valid;
                    phy.RxElecIdle <= lb_valid ? 1'b0 : 1'b1;
                    phy.RxStatus   <= lb_valid ? `PIPE3_RXSTATUS_RECEIVED : `PIPE3_RXSTATUS_IDLE;
                end
                ST_LOWPWR: begin
                    phy.RxElecIdle <= 1'b1;
                    phy.RxValid    <= 1'b0;
                    phy.RxStatus   <= `PIPE3_RXSTATUS_IDLE;
                end
                default: begin   // RST / P0
                    phy.RxElecIdle <= phy.TxElecIdle ? 1'b1 : 1'b0;
                    phy.RxValid    <= 1'b0;
                    phy.RxStatus   <= phy.TxElecIdle ? `PIPE3_RXSTATUS_IDLE : `PIPE3_RXSTATUS_NOT_IDLE;
                end
            endcase

            // PhyStatus：posedge 检测到变化 -> 本 negedge 输出 1 拍脉冲
            phy.PhyStatus <= status_pulse;
            phy_status_d  <= phy.PhyStatus;
        end
        // 调试观察口
        phy.dbg_tx_words <= tx_words;
        phy.dbg_rx_words <= rx_words;
        phy.dbg_errs     <= err_cnt;
    end

    //------------------------------------------------------------------ 错误记录
    task automatic error(input string msg);
        begin
            err_cnt = err_cnt + 32'd1;
            $display("[%0t] PIPE3-PHY-LITE ERROR: %0s", $time, msg);
        end
    endtask

    // 初始化
    initial begin
        state       = ST_RST;
        err_cnt     = 32'd0;
        detect_cnt  = 3'd0;
        tx_words    = 32'd0;
        rx_words    = 32'd0;
        lb_data     = {`PIPE3_DATA_W{1'b0}};
        lb_k        = {`PIPE3_K_W{1'b0}};
        lb_valid    = 1'b0;
        prev_phymode_chg = `PIPE3_P0;
        status_pulse     = 1'b0;
        prev_reset       = 1'b1;
        prev_rate_chg    = 1'b0;
        prev_rxidle      = 1'b1;
        phy.RxData      = {`PIPE3_DATA_W{1'b0}};
        phy.RxDataK     = {`PIPE3_K_W{1'b0}};
        phy.RxValid     = 1'b0;
        phy.RxElecIdle  = 1'b1;
        phy.RxStatus    = `PIPE3_RXSTATUS_IDLE;
        phy.RxTermination = 1'b0;
        phy.PowerPresent  = 1'b1;
        phy.PhyStatus   = 1'b0;
        prev_rxidle     = 1'b1;
        phy.dbg_tx_words = 32'd0;
        phy.dbg_rx_words = 32'd0;
        phy.dbg_errs     = 32'd0;
    end

endmodule
