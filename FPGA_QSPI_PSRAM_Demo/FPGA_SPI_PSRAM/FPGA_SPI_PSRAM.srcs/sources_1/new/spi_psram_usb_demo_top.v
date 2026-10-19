`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2025/08/19 23:39:58
// Design Name: 
// Module Name: a7_9361_usb_top
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

module psram_usb_demo_top
(
    // GTP signals
    // These signals are used for USB3.0 5Gbps high speed interface
    input  gtx_refclk_n,
    input  gtx_refclk_p,
    input  gtx_rxn,
    input  gtx_rxp,
    output  gtx_txn,
    output  gtx_txp,
    // USB2.0 FS signals
    output wire        usb_dp_pull,  // connect to USB D+ by an 1.5k resistor
    inout              usb_dp,       // connect to USB D+
    inout              usb_dn,       // connect to USB D-
    output wire        usb_oe,       // connect to USB buffer enable
    // debug output info, only for USB developers, can be ignored for normally use
    // output wire        uart_tx       // If you want to see the debug info of USB device core, please connect this UART signal to host-PC (UART format: 115200,8,n,1), otherwise you can ignore this signal.
    
    //PSRAM_SPI接口部分
    output               psram_spi_clk,
    output               psram_spi_csn,
    output               psram_spi_mosi, //also spi_mosi
    input                psram_spi_miso,  //also spi_miso
    inout                psram_spi_sio2,  // used for QSPI mode
    inout                psram_spi_sio3, // used for QSPI mode


    //收发控制部分
    output               en_agc,
    output  reg          enable,
    output  reg          txnrx,
    output               chip_resetb,
    // output               sync_in,
    output      [3:0]    ctrl_in,
    input       [7:0]    ctrl_out,


    // ---------------------------SYS clock(external 50MHz oscillator)----------------------
    input  wire        sys_clk,     // connect to a 50MHz oscillator
    input  wire [1:0]    key,          // connect to two push buttons, 0=pressed, 1=released. 
    output wire [2:0]       led          // 1: USB connected , 0: USB disconnected
);

//1  --------------------------Clock and reset signals--------------------------
  wire clk_40m;  // 40MHz clock, used for ad9361
  wire clk60mhz;  // 60MHz clock, used for usb_serial_top
  wire clk_cpu_100M;  // 100MHz clock, used for cpu
  clk_wiz_0 clk_sys_pll
  (
  // Clock out ports
  .clk_out_usb(clk60mhz),     // output clk_out1
  .clk_out_40M(clk_40m),     // output clk_out2
  .clk_out_cpu(clk_cpu_100M),     // output clk_out3
  // Status and control signals
  .reset(1'b0), // input reset , active high
  .locked(clk_locked),       // output locked
  // Clock in ports
  .clk_in1(sys_clk));      // input clk_in1

  //TODO:reset signal should generate from PLL clk_locked,user input,count

  //--------------------------Clock and reset signals end--------------------------


//--------------------------AD9361 signals end--------------------------


//----------------------------AD9361 user code--------------------------
initial begin
    // led = 2'b01             ;
   // txnrx <= 1'b0           ;
    dac_in_valid <= 1'b0    ;
    dac_in_valid_d <= 1'b0;
end
/*---------------------------三、复位功能（如果有硬件复位则不需要这段）------------------------------*/
//cnt_resetn(延迟255周期)
always @ (posedge clk_40m)
begin
  if (cnt_resetn == 8'hfe) begin
      cnt_resetn <= 8'hff;
  end
  else if( cnt_resetn < 8'hfe) begin
      cnt_resetn <= cnt_resetn + 1;
  end
end

//255个计数，拉高复位rstr
always @ (posedge clk_40m)
begin
  if (cnt_resetn == 8'hff) begin
    rst_reg <= 1'b1;
  end
  else  begin
    rst_reg <= 1'b0;
  end
end
/*---------------------------四、assign define------------------------------*/
assign      dac_r1_mode = 1'b1        ;     
assign      adc_r1_mode = 1'b1        ;    


/*---------------------------五、模块例化------------------------------*/
ad9361_dev_if u_ad9361_dev_if(
    .data_clk          (data_clk),
    //接收数据端 input           
    .rx_data_in_p      (rx_data_in_p),     
    .rx_data_in_n      (rx_data_in_n),     
    .rx_clk_in_p       (rx_clk_in_p),  
    .rx_clk_in_n       (rx_clk_in_n),  
    .rx_frame_in_p     (rx_frame_in_p),      
    .rx_frame_in_n     (rx_frame_in_n), 
    //output 采集到的数据数据合并6转12位     
    .adc_data_out_i1   (adc_data_out_i1),      
    .adc_data_out_q1   (adc_data_out_q1),      
    .adc_out_valid     (adc_out_valid),      
    .adc_status        (adc_status),  
    //需要发送的数据
    .dac_data_in_i1    (dac_data_in_i1),      
    .dac_data_in_q1    (dac_data_in_q1),      
    .dac_in_valid      (dac_in_valid), 
    //发送前处理 12位转6位 
    .tx_data_out_p     (tx_data_out_p),      
    .tx_data_out_n     (tx_data_out_n),      
    .tx_clk_out_p      (tx_clk_out_p),      
    .tx_clk_out_n      (tx_clk_out_n),      
    .tx_frame_out_p    (tx_frame_out_p),      
    .tx_frame_out_n    (tx_frame_out_n),      
    .dac_r1_mode       (dac_r1_mode),  
    .adc_r1_mode       (adc_r1_mode),
    
    .rx_frame_s_reg    (rx_frame_s_reg),
    .tx_data_sel_s_reg (tx_data_sel_s_reg),
    .tx_frame_reg      (tx_frame_reg)
);
// TODO: microblaze need output init_done,chip_resetb,//txnrx,enable暂时可以先用逻辑的？
// AD9361 control signal.
assign      en_agc      = 1'b0        ;
// assign      sync_in     = 1'b1        ;
assign      ctrl_in     = 4'b0000     ;
//-------------microblaze connect ad9361_spi and ad9361_controlio----------------
//connect cpu spi to ad9361_spi
// assign spi_clk = cpu_spi_sck;
// assign spi_csn = cpu_spi_cs;
// assign spi_mosi = cpu_spi_mosi;
// assign cpu_spi_miso = spi_miso;
// //connect cpu gpio to ad9361_controlio
// assign ctrl_in = cpu_gpio_out[3:0];
// assign chip_resetb = cpu_gpio_out[4];
// // assign txnrx = cpu_gpio_out[5];
// // assign enable = cpu_gpio_out[6];
// assign en_agc = cpu_gpio_out[7];
// assign ad9361_init_done = cpu_gpio_out[8]; 

// assign cpu_gpio_in[7:0] = ctrl_out; 



ad9361_spi  u_ad9361_spi(
   .clk               (clk_40m),      
   .rst_n             (rst_reg),
   //input
   .read              (read),
   .write             (write),
   .address           (address),
   .writedata         (writedata),  
   .spi_miso           (spi_miso),
   //output
   .readdata          (readdata),  
   .waitrequest       (waitrequest),  
   .spi_clk           (spi_clk),
   .spi_csn           (spi_csn),
   .spi_mosi           (spi_mosi)
);

ad9361_init u_ad9361_init(
    .clk               (clk_40m),              
    .rst_n             (rst_reg),  
    //input
    .readdata          (readdata),      
    .waitrequest       (waitrequest),  
    //output        
    .read              (read),  
    .write             (write),  
    .address           (address),  
    .writedata         (writedata),      
    .chip_rst_n        (chip_resetb),      
    .init_done         (ad9361_init_done),   
    .init_index        (init_index),
    .delay_cnt_index   (delay_cnt_index),
    .state_reg         (state_reg),
    .command_reg       (command_reg),
    .ad9361_lut_t      (ad9361_lut_t  )
);

ad9361_lut u_ad9361_lut(
    .clk        (clk_40m),
    .index      (init_index),
    .ad9361_lut_t (ad9361_lut_t)
);


/*---------------------------六、初始化成功后处理------------------------------*/

//get dac_in_valid from ad9361_init_done in clk_40m 
always @(posedge clk_40m) begin
    if(ad9361_init_done == 1'b1) begin
        dac_in_valid_d <= 1'b1;
    end
    else;
end
//sync dac_in_valid to data_clk
always @(posedge data_clk) begin
    dac_in_valid <= dac_in_valid_d;
end

always @(posedge clk_40m or negedge rst_reg)
begin
    if(!rst_reg)begin
       txnrx <= 1'b0;
       enable<= 1'b0;
    end
    else begin 
      //  if (init_index == 13'd2577)begin //TODO:条件应该修改为init_done
      if(ad9361_init_done == 1'b1)begin
             txnrx <= 1'b1; 
             enable<= 1'b0;
       end
       else;
   end
end


/*---------------------------八、观察信号------------------------------*/
ila_0 u_ila_1 (
	.clk(clk_cpu_100M), // input wire clk

	.probe0(adc_data_out_i1), // input wire [11:0]  probe0    观察接收i路信号
	.probe1(adc_data_out_q1), // input wire [11:0]  probe1    观察接收q路信号
	.probe2(dac_data_in_i1), // input wire [11:0]  probe2     观察发i路信号
	.probe3(dac_data_in_q1), // input wire [11:0]  probe3     观察发q路信号
	.probe4(tx_data_sel_s_reg), // input wire [3:0]  probe4   观察接tx_frame4位路信号
	.probe5(tx_frame_reg), // input wire [0:0]  probe5        观察接tx_frame1位路信号
	.probe6(dac_in_valid), // input wire [0:0]  probe6        观察发送有效信号路信号
    .probe7(init_index), // input wire [13:0]  probe7         观察初始化到哪个寄存器信号
    .probe8(rx_frame_s_reg), // input wire [3:0]  probe8      观察接rx_frame路信号
	.probe9(adc_out_valid) // input wire [0:0]  probe9        观察接收有效信号路信号
);

// ---------------------------AD9361 user code end--------------------------


  wire cpuuart_rx,cpuuart_tx,cpu_uart_int;

  // USB-CDC Serial port device
  //-------------------------------------------------------------------------------------------------------------------------------------

  // here we simply make a loopback connection for testing, but convert lowercase letters to uppercase.
  // When using minicom/hyperterminal/serial-assistant to send data from the host to the device, the send data will be returned.
  wire [ 7:0] recv_data,send_data;
  wire        recv_valid,send_valid;
  wire recv_data_empty, tx_data_empty;
  wire [7:0] simple_uart_datain, simple_uart_dataout;
  wire simple_uart_rx_done,simple_uart_tx_done;
  wire usbfs_connected; // USB-CDC connected status, 1: connected, 0: disconnected
  // wire        send_ready;

  usb_serial_top #(
      .DEBUG           ( "FALSE"             )    // If you want to see the debug info of USB device core, set this parameter to "TRUE"
  ) u_usb_serial (
      .rstn            ( clk_locked ),
      .clk             ( clk60mhz            ),
      // USB signals
      .usb_dp_pull     ( usb_dp_pull              ),
      .usb_dp          ( usb_dp              ),
      .usb_dn          ( usb_dn              ),
      // USB reset output
      .usb_rstn        ( usbfs_connected     ),   // 1: connected , 0: disconnected (when USB cable unplug, or when system reset (rstn=0))
      // CDC receive data (host-to-device)
      .recv_data       ( recv_data           ),   // received data byte
      .recv_valid      ( recv_valid          ),   // when recv_valid=1 pulses, a data byte is received on recv_data
      // CDC send data (device-to-host)
      .send_data       ( send_data           ),   // 
      .send_valid      ( simple_uart_rx_done_edge )   // when send_valid=1, a data byte is sent to the host.
      // .send_ready      (                     ),   // ignore send_ready, ignore the situation that the send buffer is full (send_ready=0). So here it will lose data when you send a large amount of data
      // // debug output info, only for USB developers, can be ignored for normally use
      // .debug_en        (                     ),
      // .debug_data      (                     ),
      // .debug_uart_tx   (                     )
  );


  //this USB IP receives data too fast(actually USB-CDC don't care baudrate), so we use a fifo to slow down the data to send it with uart
  fifo_8 fifo_8_uarttx
  (
    .clk(clk60mhz),
    .rst(1'b0),
    .din(recv_data),
    .wr_en(recv_valid),
    .rd_en(simple_uart_tx_done), //only when tx_done is high, read data from fifo
    .dout(simple_uart_datain),
    // .full(user_w_write_8_full),
    .empty(recv_data_empty)
    );

    // use this tx module to send data to the microblaze core,so get data from USB-CDC(temp use)
    simple_uart_tx #(
        .BAUD_RATE(230400),
        .CLK_FREQ(28'd60_000_000)
    ) uart_tx_inst (
        .clk(clk60mhz),
        .rst_n(clk_locked),
        .tx_data(simple_uart_datain),
        .tx_en((!recv_data_empty)), //send data to tx when recv_data is not empty and tx_done
        .tx(cpuuart_rx), //to CPU rx
        .tx_done(simple_uart_tx_done) 
    );
    // Instantiate the simple_uart_tx module
    // Instantiate the simple_uart_rx module
    simple_uart_rx #(
        .BAUD_RATE(230400),
        .CLK_FREQ(28'd60_000_000)
    ) uart_rx_inst (
        .clk(clk60mhz),
        .rst_n(clk_locked),
        .rx(cpuuart_tx), //from CPU tx
        .rx_data(send_data), //to USB-CDC send_data
        .rx_done(simple_uart_rx_done) //send data to USB-CDC when rx_done is high
    );
    // assign cpuuart_tx = cpuuart_rx; //loopback test, send data to itself

  // Clock and quiesce
  wire 	bus_clk;
  wire 	quiesce;

  //  // Memory array
  //  reg [7:0] 	demoarray[0:31];

  //  // Wires related to /dev/xillyusb_NN_mem_8
  //  wire       user_r_mem_8_rden;
  //  wire       user_r_mem_8_empty;
  //  reg [7:0]  user_r_mem_8_data;
  //  wire       user_r_mem_8_eof;
  //  wire       user_r_mem_8_open;
  //  wire       user_w_mem_8_wren;
  //  wire       user_w_mem_8_full;
  //  wire [7:0] user_w_mem_8_data;
  //  wire       user_w_mem_8_open;
  //  wire [4:0] user_mem_8_addr;
  //  wire       user_mem_8_addr_update;

   // Wires related to /dev/xillyusb_NN_read_32
   wire       user_r_read_32_rden;
   wire       user_r_read_32_empty;
   wire [31:0] user_r_read_32_data;
   wire        user_r_read_32_eof;
   wire        user_r_read_32_open;

   // Wires related to /dev/xillyusb_NN_read_8
   wire        user_r_read_8_rden;
   wire        user_r_read_8_empty;
   wire [7:0]  user_r_read_8_data;
   wire        user_r_read_8_eof;
   wire        user_r_read_8_open;

   // Wires related to /dev/xillyusb_NN_write_32
   wire        user_w_write_32_wren;
   wire        user_w_write_32_full;
   wire [31:0] user_w_write_32_data;
   wire        user_w_write_32_open;

   // Wires related to /dev/xillyusb_NN_write_8
   wire        user_w_write_8_wren;
   wire        user_w_write_8_full;
   wire [7:0]  user_w_write_8_data;
   wire        user_w_write_8_open;

   xillyusb xillyusb_ins (
    // // Ports related to /dev/xillyusb_NN_mem_8
    // // FPGA to CPU signals:
    // .user_r_mem_8_rden(user_r_mem_8_rden),
    // .user_r_mem_8_empty(1'b0), //user_r_mem_8_empty),
    // .user_r_mem_8_data(user_r_mem_8_data),
    // .user_r_mem_8_eof(user_r_mem_8_eof),
    // .user_r_mem_8_open(user_r_mem_8_open),

    // // CPU to FPGA signals:
    // .user_w_mem_8_wren(user_w_mem_8_wren),
    // .user_w_mem_8_full(1'b0), //user_w_mem_8_full),
    // .user_w_mem_8_data(user_w_mem_8_data),
    // .user_w_mem_8_open(user_w_mem_8_open),

    // // Address signals:
    // .user_mem_8_addr(user_mem_8_addr),
    // .user_mem_8_addr_update(user_mem_8_addr_update),

    // Ports related to /dev/xillyusb_NN_read_32
    // FPGA to CPU signals:
    .user_r_read_32_rden(user_r_read_32_rden),
    .user_r_read_32_empty(user_r_read_32_empty), //user_r_read_32_empty),
    .user_r_read_32_data(user_r_read_32_data),
    .user_r_read_32_eof(user_r_read_32_eof),
    .user_r_read_32_open(user_r_read_32_open),

    // Ports related to /dev/xillyusb_NN_write_32
    // CPU to FPGA signals:
    .user_w_write_32_wren(user_w_write_32_wren),
    .user_w_write_32_full(user_w_write_32_full), //user_w_write_32_full),
    .user_w_write_32_data(user_w_write_32_data),
    .user_w_write_32_open(user_w_write_32_open),

    // Ports related to /dev/xillyusb_NN_read_8
    // FPGA to CPU signals:
    .user_r_read_8_rden(user_r_read_8_rden),
    .user_r_read_8_empty(1'b0), //user_r_read_8_empty),
    .user_r_read_8_data(user_r_read_8_data),
    .user_r_read_8_eof(user_r_read_8_eof),
    .user_r_read_8_open(user_r_read_8_open),

    // Ports related to /dev/xillyusb_NN_write_8
    // CPU to FPGA signals:
    .user_w_write_8_wren(user_w_write_8_wren),
    .user_w_write_8_full(1'b0), //user_w_write_8_full),
    .user_w_write_8_data(user_w_write_8_data),
    .user_w_write_8_open(user_w_write_8_open),

    // General signals
    .gtx_refclk_n(gtx_refclk_n),
    .gtx_refclk_p(gtx_refclk_p),
    .gtx_rxn(gtx_rxn),
    .gtx_rxp(gtx_rxp),
    .gtx_txn(gtx_txn),
    .gtx_txp(gtx_txp),

//   .gpio_led(),

    .bus_clk(bus_clk),
    .quiesce(quiesce)
    );

  //  // A simple inferred RAM
  //  always @(posedge bus_clk)
  //    begin
	// if (user_w_mem_8_wren)
	//   demoarray[user_mem_8_addr] <= user_w_mem_8_data;

	// if (user_r_mem_8_rden)
	//   user_r_mem_8_data <= demoarray[user_mem_8_addr];
  //    end

  //  assign  user_r_mem_8_empty = 0;
  //  assign  user_r_mem_8_eof = 0;
  //  assign  user_w_mem_8_full = 0;

   // 32-bit loopback
//    fifo_32 fifo_32_ins
//      (
//       .clk(bus_clk),
//       .rst(!user_w_write_32_open && !user_r_read_32_open),
//       .din(user_w_write_32_data),
//       .wr_en(user_w_write_32_wren),
//       .rd_en(user_r_read_32_rden),
//       .dout(user_r_read_32_data),
//       .full(user_w_write_32_full),
//       .empty(user_r_read_32_empty)
//       );

   assign  user_r_read_32_eof = 0;

   // 8-bit loopback
   fifo_8 fifo_8_ins
     (
      .clk(bus_clk),
      .rst(!user_w_write_8_open && !user_r_read_8_open),
      .din(user_w_write_8_data),
      .wr_en(user_w_write_8_wren),
      .rd_en(user_r_read_8_rden),
      .dout(user_r_read_8_data),
      .full(user_w_write_8_full),
      .empty(user_r_read_8_empty)
      );

   assign  user_r_read_8_eof = 0;

wire adc_fifo_full,dac_fifo_empty;
//FIFO for USB readout,ad9361 write data in
fifo_generator_0 dfifo_32_ins_0 (
  .rst(!rst_reg),        // input wire rst
  .wr_clk(data_clk),  // input wire wr_clk
  .rd_clk(bus_clk),  // input wire rd_clk
  .din({{4{1'b0}},adc_data_out_q1,{4{1'b0}},adc_data_out_i1}),        // input wire [31 : 0] din // 高位不足 暂时填充0，带宽够用
  .wr_en(adc_out_valid),    // input wire wr_en //TODO:use external signal to control write enable
  .rd_en(user_r_read_32_rden),    // input wire rd_en
  .dout(user_r_read_32_data),      // output wire [31 : 0] dout
  .full(adc_fifo_full),      // output wire full //don't care now,just keep it running
  .empty(user_r_read_32_empty)    // output wire empty
);


//FIFO for USB write to AD9361 IQ
fifo_generator_0 dfifo_32_ins_1 (
  .rst(!rst_reg),        // input wire rst
  .wr_clk(bus_clk),  // input wire wr_clk
  .rd_clk(data_clk),  // input wire rd_clk
  .din(user_w_write_32_data),        // input wire [31 : 0] din // 高位不足 暂时填充0，带宽够用
  .wr_en(user_w_write_32_wren),    // input wire wr_en 
  .rd_en(dac_in_valid),    // input wire rd_en //TODO:use external signal to control write enable
  .dout({{4{1'b0}},dac_data_in_q1,{4{1'b0}},dac_data_in_i1}),      // output wire [31 : 0] dout
  .full(user_w_write_32_full),      // output wire full //if fifo is full, let USB don't write data to fifo
  .empty(dac_fifo_empty)    // output wire empty //don't care now,just keep it running
);
`endif

endmodule
