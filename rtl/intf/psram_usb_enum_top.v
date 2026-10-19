`timescale 1ns / 1ps

// USB enumeration baseline, created 2026-09-07.
// User channels deliberately apply backpressure; PSRAM stays deselected.
module psram_usb_enum_top (
    input  wire       gtx_rxn,
    input  wire       gtx_rxp,
    output wire       gtx_txn,
    output wire       gtx_txp,
    input  wire       gtx_refclk_n,
    input  wire       gtx_refclk_p,
    output wire       psram_csn,
    output wire       psram_sclk,
    inout  wire [3:0] psram_io,
    output wire [2:0] led
);

    wire [7:0] usb_gpio_led;

    assign psram_csn  = 1'b1;
    assign psram_sclk = 1'b0;
    assign psram_io   = 4'bzzzz;
    assign led       = usb_gpio_led[2:0];

    xillyusb xillyusb_ins (
        .gtx_rxn(gtx_rxn),
        .gtx_rxp(gtx_rxp),
        .gtx_txn(gtx_txn),
        .gtx_txp(gtx_txp),
        .gtx_refclk_n(gtx_refclk_n),
        .gtx_refclk_p(gtx_refclk_p),
        .gpio_led(usb_gpio_led),
        .bus_clk(),
        .quiesce(),
        .user_w_write_32_wren(),
        .user_w_write_32_data(),
        .user_w_write_32_full(1'b1),
        .user_w_write_32_open(),
        .user_w_write_8_wren(),
        .user_w_write_8_data(),
        .user_w_write_8_full(1'b1),
        .user_w_write_8_open(),
        .user_w_mem_8_wren(),
        .user_w_mem_8_data(),
        .user_w_mem_8_full(1'b1),
        .user_w_mem_8_open(),
        .user_r_mem_8_rden(),
        .user_r_mem_8_data(8'b0),
        .user_r_mem_8_empty(1'b1),
        .user_r_mem_8_eof(1'b0),
        .user_r_mem_8_open(),
        .user_mem_8_addr(),
        .user_mem_8_addr_update(),
        .user_r_read_32_rden(),
        .user_r_read_32_data(32'b0),
        .user_r_read_32_empty(1'b1),
        .user_r_read_32_eof(1'b0),
        .user_r_read_32_open(),
        .user_r_read_8_rden(),
        .user_r_read_8_data(8'b0),
        .user_r_read_8_empty(1'b1),
        .user_r_read_8_eof(1'b0),
        .user_r_read_8_open()
    );

endmodule
