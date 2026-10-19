# 设计说明

## 速率对比

| SPI_PSRAM         | HyperRAM        | SDRAM                 |      | DDR3 on A7    |      |
| ----------------- | --------------- | --------------------- | ---- | ------------- | ---- |
| 66.5MB/s(burst)   | 400 MB/s(8BIT)  | **150~230 MB/s** 左右 |      | 900~1040 MB/s |      |
| 42MB/s(跨页burst) | 800 MB/s(16bit) |                       |      |               |      |
| 16.6MB/s(只靠SPI) |                 |                       |      |               |      |

SPI_PSRAM的定位就是稍微便宜，线最少，速率勉强够用的场合，但是HyperRAM可能是最折中的。

# 参考设计

**efabless/EF_PSRAM_CTRL** [github.com/efabless/EF_PSRAM_CTRL](https://github.com/efabless/EF_PSRAM_CTRL)：这个是真正的 QSPI/QPI PSRAM 控制器，支持 SPI/QSPI/QPI 三种模式，命令集和你的芯片完全对应，是目前最值得参考的开源实现，缺点是面向 ASIC 设计，移植到 Xilinx 需要自己补 IOBUF 三态控制。

**machdyne/qqspi** [github.com/machdyne/qqspi](https://github.com/machdyne/qqspi)：有 QSPI PSRAM 的 Verilog 示例，相对轻量，可以作为补充参考。



