// Pure-PIPE USB3 device IP: controller + application layer + IP boundary.
// Single source list for simulation (Verilator sim.toml) and synthesis.
// Paths are relative to this file's directory (user/src/core).
// Include directory: common/include (usb3_const.vh, usb3_desc_len.vh,
// usb3_desc_data.vh).
//
// common/ : generation independent (CRC, link queues, protocol, EP0,
//           endpoint buffers, LFPS trace, controller top).
// gen1/   : USB 3.2 Gen1 (5 Gb/s, 8b/10b): PIPE, LTSSM, scrambler, link.
common/crc/usb3_crc_cw.v
common/crc/usb3_crc_hp.v
common/crc/usb3_crc_dpp32_rx.v
common/crc/usb3_crc_dpp32_tx.v
common/crc/usb3_crc_dpp24.v
common/crc/usb3_crc_dpp16.v
common/crc/usb3_crc_dpp8.v
common/link/usb3_link_hp_queue.v
common/link/usb3_link_lcmd_queue.v
common/buffer/usb3_in_bank.v
common/buffer/usb3_in_buf.v
common/buffer/usb3_out_buf.v
common/protocol/usb3_ep0.v
common/protocol/usb3_out_seq.sv
common/protocol/usb3_protocol.sv
common/usb3_lfps_trace.v
common/usb3_controller.sv
gen1/usb3_g1_lfsr.v
gen1/usb3_g1_scramble.v
gen1/usb3_g1_descramble.v
gen1/usb3_g1_pipe.v
gen1/usb3_g1_ltssm.v
gen1/usb3_g1_link.v
../app/usb3_app_ctrl_xfer.v
../app/usb3_app_ep_in.sv
../app/usb3_app_ep_out.sv
../app/usb3_app.sv
usb3_pipe_device.sv
