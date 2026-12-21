# GTP transceiver wrapper sources: plain RTL around Xilinx primitives only
# (GTPE2_CHANNEL/COMMON, IBUFDS_GTE2, MMCME2/PLLE2, BUFG). Originally produced
# by gtwizard v3.6 and patched by hand; no IP core is generated or imported.
# 5.0 Gb/s, 125 MHz refclk, 8B/10B, 40-bit internal / 32-bit user interface,
# raw RX OOB path (PCS_RSVD_ATTR[8]=1, RXELECIDLEMODE=00, RXOOB_CLK_CFG=PMA).
# Paths are relative to this file.
usb3_gtp.v
usb3_gtp_gt.v
usb3_gtp_multi_gt.v
usb3_gtp_init.v
reset/usb3_gtp_gtrxreset_seq.v
reset/usb3_gtp_rx_startup_fsm.v
reset/usb3_gtp_rxpmarst_seq.v
reset/usb3_gtp_rxrate_seq.v
reset/usb3_gtp_sync_block.v
reset/usb3_gtp_tx_startup_fsm.v
support/usb3_gtp_clock_module.v
support/usb3_gtp_cpll_railing.v
support/usb3_gtp_common.v
support/usb3_gtp_common_reset.v
support/usb3_gtp_gt_usrclk_source.v
support/usb3_gtp_support.v
