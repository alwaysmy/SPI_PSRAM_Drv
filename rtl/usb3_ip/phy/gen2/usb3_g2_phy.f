// USB 3.2 Gen 2 (10 Gb/s) PHY, vendor independent: 128b/132b block coding
// (scrambler, block gearbox/aligner, Ordered Sets, DC Balance) on raw
// transceiver words, Training Sequences and the Idle Symbol handshake.
// Gen 2 counterpart of the GTP 8b/10b hard logic + phy/gen1. Rewritten in
// SystemVerilog from usb3_pipe (enjoy-digital, BSD-2, commit b2fcaf2).
// Paths are relative to this file. Include directories: include
// (usb3_g2_block.vh) and ../../core/gen2/include (usb3_g2_framing.vh, Logical
// Idle). Needs ../../memory/cdc/cdc_pulse_sync.sv.
usb3_g2_scrambler.sv
usb3_g2_block_gearbox.sv
usb3_g2_block_aligner.sv
usb3_g2_tx.sv
usb3_g2_tx_dc_balance.sv
usb3_g2_rx.sv
usb3_g2_tx_datapath.sv
usb3_g2_rx_datapath.sv
usb3_g2_phy.sv
