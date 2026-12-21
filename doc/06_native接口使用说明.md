# Native 接口使用说明（psram_native_wrap v1.1，2026-12-21）

> 模块：`SPI_PSRAM_NativePort/psram_native_wrap.v`（内含 `rtl/core/psram_ctrl_core.v`）
> 定位：单时钟域原生存储端口，最薄集成面；AXI4 见 `doc/07_AXI4接口使用说明.md`，顶层/USB3 桥接口见 `docs/INTERFACE.md`。

## 1. 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| DW | 32 | 数据位宽，8 的倍数（8/16/32/64…）；每拍字节 BPB=DW/8（须为 2 的幂） |
| AW | 23 | 字节地址位宽（8MB，PSRAM A[22:0]） |
| BURST_BYTES | 32（USB3 顶层配 64） | 单笔事务最大字节数，须为 BPB 整数倍；底层的 `psram_phy_stream` 会自动按 1 KB 页边界与 `TCEM_US` 切片 |
| CLK_FREQ_MHZ | 50（实板配 125/160/200） | **引擎时钟频率**（1:2 gear 下 = 2×sclk；用于 tPU=150µs 计时，务必按实际引擎频率传） |
| INIT_US | 150 | 上电初始化等待 |
| INIT_RETRY | 3 | 读 ID 失败重试次数 |

## 2. 端口

```verilog
psram_native_wrap #(.DW(32), .AW(23), .BURST_BYTES(32), .CLK_FREQ_MHZ(100)) u_psram (
    .clk, .rst_n,                        // 单时钟域；rst_n 建议 PLL locked 同步复位
    // 写口
    .wr_addr  (23'h001000),              // 字节地址（任意对齐）
    .wr_len   (6'd16),                   // 本笔字节数 1~32（6bit = $clog2(33)）
    .wr_data  (32'h...),                 // 数据，字节 g=bits[8g+:8] 对应该拍第 g 字节（小地址在低位字节）
    .wr_valid, .wr_ready,
    // 读口
    .rd_addr, .rd_len(6'd16), .rd_req, .rd_accept,
    .rd_data, .rd_valid, .rd_ready,
    // 状态
    .init_done, .cal_pass, .dbg_info[7:0], .wr_busy, .rd_busy,
    // QSPI PHY 事务接口（接 psram_phy_ef 或自有 SPI FIFO 桥，见 doc/03 §1.1/§3）
    .txn_*, .wbyte*, .rbyte*, .qpi_mode
);
```

## 3. 写时序（第一拍带 {addr,len}，随后 ceil(len/BPB) 拍数据）

```
要求写 16B（BPB=4，共 4 拍）：
cycle  1: wr_valid=1 wr_addr=X wr_len=16 wr_data=D0   ← 地址+长度+首拍数据
cycle  2: wr_valid=1 wr_data=D1
cycle  3: wr_valid=1 wr_data=D2
cycle  4: wr_valid=1 wr_data=D3    ← 收满 16B，内部开始 SPI 事务
          wr_ready=0 直到事务完成（单缓冲）
```
- **末拍允许超出 len 的字节被忽略**（按 wr_len 截断）
- `wr_ready=0` 期间保持 valid 与数据不变（标准 valid/ready 背压）
- init_done=0 期间 wr_ready 恒 0

## 4. 读时序（请求登记 + 流式返回）

```
cycle  1: rd_req=1 rd_addr=X rd_len=16
cycle  2: rd_accept=1（登记成功，可撤销 req）      ← 未 accept 前保持 req
...（内部排队+SPI 事务，延迟不定）
cycle  N: rd_valid=1 rd_data=R0 → 用户 rd_ready=1 消费
cycle N+1..N+3: R1..R3（共 4 拍），末拍高位字节若超出 rd_len 无意义
```
- **rd_valid 数据顺序 = rd_req 顺序**，无固定延迟（写读仲裁轮转）
- 读数据先整体缓冲再流出：**用户反压不会拉长 CS# 低电平**（tCEM 安全），可随意暂停
- 单读槽位：`rd_busy=1` 期间新 rd_req 被忽略（rd_accept 不出现）

## 5. 状态位

| 信号 | 含义 |
|---|---|
| init_done | 150µs + 复位 + 读 ID(KGD=0x5D) + 进 QPI 完成；之前所有请求被忽略 |
| cal_pass | 预留（>84MHz 采样训练），当前恒 1 |
| dbg_info[0] | ID 校验失败锁定（需复位恢复） |
| dbg_info[1] | PHY 事务错误（粘滞） |
| wr_full / rd_busy | 内部占用，可用于上层流控参考 |

## 6. 集成注意

1. **单时钟域**：wr/rd 同用 clk；若上游是异步时钟，在外层用异步 FIFO 桥（drawio 的 wr_clk→ram_clk 规划即此，未内置）。
2. **吞吐预期**（DW=32、BURST_BYTES=32、引擎 32B/CS#）：32B 读 78 sclk、写 72 sclk →
   50MHz sclk 约 20.5/22.2 MB/s；连续同向访问效率最高，读写交替有轮转开销。
3. PHY 侧对接：推荐直接配 `rtl/phy/psram_phy_stream.v` + `rtl/phy/qspi_io.v`（流式零气泡、硬件自动 1 KB 分段与 `tCEM` 保护，已替代旧 `psram_phy_ef`）。注意 `psram_phy_stream` 写侧零气泡、读侧要求始终 ready，`psram_ctrl_core` 已原生满足该契约。
4. 字节序：小地址在低位字节（`wr_data[7:0]` = burst 内第 0 字节）。
