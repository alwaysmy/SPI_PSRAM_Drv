// USB 3.2 Gen 2 (10 Gb/s) controller side, from the PIPE Data Blocks up:
// SuperSpeedPlus Polling (SCD/LBPM) and Gen 2 packet framing between the Link
// Layer word pairs and the PHY Data Blocks. Rewritten in SystemVerilog from
// usb3_pipe (enjoy-digital, BSD-2, commit b2fcaf2); see
// docs/usb3_gen2_notes.md. Paths are relative to this file.
// Include directory: include (usb3_g2_framing.vh).
// Needs ../../memory/cdc (cdc_stream_fifo, cdc_pulse_sync).
// Not yet connected to the controller: the SuperSpeedPlus Link Layer (4-bit
// header sequence numbers, Type 1/Type 2 credits) and the Gen 2 LTSSM are
// not ported.
usb3_g2_lfps_ssp.sv
usb3_g2_ssp_polling.sv
usb3_g2_words_window.sv
usb3_g2_tx_framer.sv
usb3_g2_tx_packer.sv
usb3_g2_rx_framing.sv
usb3_g2_link_tx.sv
usb3_g2_link_rx.sv
usb3_g2_link_framing.sv
