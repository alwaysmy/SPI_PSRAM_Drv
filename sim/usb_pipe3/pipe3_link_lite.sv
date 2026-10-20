//=============================================================================================
// pipe3_link_lite.sv : PIPE3 link 侧驱动模型（VIP-lite 前置扦插件）
//
// 用途：给 PIPE3 PHY DUT（自研或第三方 IP）提供 link 侧激励与检查，做接口契约级验证：
//       复位序列、P0 进入、发送数据、receiver detection、loopback 回环、低功耗 P1..P3、
//       Rate 切换。所有驱动在 PCLK 下降沿，采样/检查在上升沿，避免竞争。
//
// 与 Synopsys USB SVT VIP 的关系：本文件是 VIP 的"前置扦插件"——接口契约与
// svt_usb_pipe3_dut_phy_if.svi 对齐；未来换 VIP 时，link_lite 的 task 序列可平移为
// UVM sequence，PHY DUT 的 wrapper 无需改动。
//=============================================================================================
`include "pipe3_defs.svh"

module pipe3_link_lite (
    pipe3_if link
);
    integer normal_errs = 0;       // 正常流程错误（必须为 0）
    integer infos       = 0;

    //------------------------------------------------------------------ 基础 task（negedge 驱动）
    task automatic drive_idle;
        begin
            link.TxData            <= {`PIPE3_DATA_W{1'b0}};
            link.TxDataK           <= {`PIPE3_K_W{1'b0}};
            link.TxElecIdle        <= 1'b1;
            link.TxDetectRxLoopback<= 1'b0;
            link.TxCompliance      <= 1'b0;
            link.TxOnesZeros       <= 1'b0;
            link.TxDeemph          <= 2'b00;
            link.TxMargin          <= 3'b000;
            link.TxSwing           <= 1'b0;
            link.RxPolarity        <= 1'b0;
            link.RxEqTraining      <= 1'b0;
            link.ElasticityBufferMode <= 1'b0;
            link.RxTermination     <= 1'b0;
        end
    endtask

    task automatic link_reset;
        begin
            @(negedge link.PCLK);
            link.Reset_n   <= 1'b0;
            link.PhyMode   <= `PIPE3_P0;
            link.PowerDown <= `PIPE3_P0;
            link.Rate      <= `PIPE3_RATE_5GT;
            link.DataBusWidth <= `PIPE3_DBW_32;
            drive_idle;
            repeat (8) @(negedge link.PCLK);
            link.Reset_n <= 1'b1;
            repeat (4) @(negedge link.PCLK);
            infos = infos + 1;
        end
    endtask

    task automatic link_enter_p0;
        begin
            @(negedge link.PCLK);
            link.PhyMode      <= `PIPE3_P0;
            link.PowerDown    <= `PIPE3_P0;
            link.Rate         <= `PIPE3_RATE_5GT;
            link.DataBusWidth <= `PIPE3_DBW_32;
            drive_idle;
            repeat (4) @(negedge link.PCLK);
            infos = infos + 1;
        end
    endtask

    // 等待 PhyStatus 脉冲（最多 64 拍）
    task automatic wait_status;
        integer k;
        begin
            k = 0;
            while ((link.PhyStatus !== 1'b1) && (k < 64)) begin
                @(posedge link.PCLK);
                k = k + 1;
            end
            if (k >= 64) begin
                normal_errs = normal_errs + 1;
                $display("[%0t] PIPE3-LINK-LITE ERROR: PhyStatus pulse timeout", $time);
            end
        end
    endtask

    // 发送 n 个 32bit 字（每字 4 symbols；首 symbol K 码由 k_first 指定）
    task automatic link_send_words(input integer n, input [31:0] seed, input bit k_first);
        integer i;
        begin
            @(negedge link.PCLK);
            link.TxElecIdle <= 1'b0;
            for (i = 0; i < n; i = i + 1) begin
                link.TxData  <= seed + i;
                link.TxDataK <= k_first ? 4'b0001 : 4'b0000;
                @(negedge link.PCLK);
            end
            link.TxElecIdle <= 1'b1;
            @(negedge link.PCLK);
            @(negedge link.PCLK);
            infos = infos + 1;
        end
    endtask

    // Receiver detection：P0 下拉高 TxDetectRxLoopback，等 RxStatus=DETECTED
    task automatic link_detect;
        integer k;
        bit seen;
        begin
            seen = 1'b0;
            @(negedge link.PCLK);
            link.TxDetectRxLoopback <= 1'b1;
            for (k = 0; k < 16; k = k + 1) begin
                @(negedge link.PCLK);
                if (k < 8) $display("[%0t] DBG detect k=%0d RxStatus=%b TxDetectRxLoopback=%b",
                                    $time, k, link.RxStatus, link.TxDetectRxLoopback);
                if (link.RxStatus === `PIPE3_RXSTATUS_DETECTED) seen = 1'b1;
            end
            if (!seen) begin
                normal_errs = normal_errs + 1;
                $display("[%0t] PIPE3-LINK-LITE ERROR: receiver detection RxStatus=DETECTED not seen", $time);
            end
            // 保持 TxDetectRxLoopback（PHY 停在 LOOPBACK，供后续 loopback 测试复用）
            repeat (2) @(negedge link.PCLK);
            infos = infos + 1;
        end
    endtask

    // Loopback：保持 TxDetectRxLoopback，发送 n 个字并逐拍比对回环数据
    // 全双工：发送 n 个字，同时收集回环数据（PHY 延迟 1 拍）
    task automatic link_loopback_test(input integer n, input [31:0] seed);
        integer i, k, got_cnt;
        logic [31:0] got [0:31];
        begin
            // 等 PHY 从 DETECT 进入 LOOPBACK 稳定（3 拍 detect + 余量）
            repeat (8) @(negedge link.PCLK);
            link.TxDetectRxLoopback <= 1'b1;
            link.TxElecIdle         <= 1'b0;
            got_cnt = 0;
            for (i = 0; i < n; i = i + 1) begin
                link.TxData  <= seed + i;
                link.TxDataK <= (i == 0) ? 4'b0001 : 4'b0000;
                @(negedge link.PCLK);
                if (link.RxValid === 1'b1) begin got[got_cnt] = link.RxData; got_cnt = got_cnt + 1; end
            end
            link.TxElecIdle <= 1'b1;
            for (k = 0; k < n + 6; k = k + 1) begin
                @(negedge link.PCLK);
                if (link.RxValid === 1'b1) begin got[got_cnt] = link.RxData; got_cnt = got_cnt + 1; end
            end
            if (got_cnt < n) begin
                normal_errs = normal_errs + 1;
                $display("[%0t] PIPE3-LINK-LITE ERROR: loopback incomplete, got %0d of %0d words",
                         $time, got_cnt, n);
            end else begin
                for (i = 0; i < n; i = i + 1) begin
                    if (got[i] !== (seed + i)) begin
                        normal_errs = normal_errs + 1;
                        $display("[%0t] PIPE3-LINK-LITE ERROR: loopback mismatch idx=%0d exp=%08h got=%08h",
                                 $time, i, seed + i, got[i]);
                    end
                end
            end
            link.TxDetectRxLoopback <= 1'b0;
            repeat (8) @(negedge link.PCLK);
            infos = infos + 1;
        end
    endtask

    task automatic link_enter_low_power(input [3:0] mode);
        begin
            @(negedge link.PCLK);
            drive_idle;
            link.PhyMode   <= mode;
            link.PowerDown <= mode;
            repeat (8) @(negedge link.PCLK);
            if (link.RxElecIdle !== 1'b1) begin
                normal_errs = normal_errs + 1;
                $display("[%0t] PIPE3-LINK-LITE ERROR: RxElecIdle=0 in low-power mode 0x%0h", $time, mode);
            end
            infos = infos + 1;
        end
    endtask

    task automatic link_exit_low_power;
        begin
            @(negedge link.PCLK);
            link.PhyMode   <= `PIPE3_P0;
            link.PowerDown <= `PIPE3_P0;
            repeat (4) @(negedge link.PCLK);
            infos = infos + 1;
        end
    endtask

    task automatic link_rate_change(input bit rate);
        begin
            @(negedge link.PCLK);
            link.Rate <= rate;
            repeat (2) @(negedge link.PCLK);
            wait_status();
            infos = infos + 1;
        end
    endtask

    //------------------------------------------------------------------ 初始化
    initial begin
        link.TxData            = {`PIPE3_DATA_W{1'b0}};
        link.TxDataK           = {`PIPE3_K_W{1'b0}};
        link.TxElecIdle        = 1'b1;
        link.TxDetectRxLoopback= 1'b0;
        link.TxCompliance      = 1'b0;
        link.TxOnesZeros       = 1'b0;
        link.PhyMode           = `PIPE3_P0;
        link.PowerDown         = `PIPE3_P0;
        link.Rate              = `PIPE3_RATE_5GT;
        link.DataBusWidth      = `PIPE3_DBW_32;
        link.Reset_n           = 1'b0;
        link.RxPolarity        = 1'b0;
        link.RxEqTraining      = 1'b0;
        link.TxDeemph          = 2'b00;
        link.TxMargin          = 3'b000;
        link.TxSwing           = 1'b0;
        link.ElasticityBufferMode = 1'b0;
        link.RxTermination     = 1'b0;
    end

endmodule
