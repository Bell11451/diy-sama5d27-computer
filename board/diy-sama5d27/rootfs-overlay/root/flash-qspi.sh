#!/bin/sh
# Program the QSPI bootloader from a running Linux system.
# Run as root after copying at91bootstrap-qspi.bin and u-boot.bin to /root.
set -e

BOOT=/root/at91bootstrap-qspi.bin
UBOOT=/root/u-boot.bin
FLASHCP=/usr/sbin/flashcp

[ -f "$BOOT" ] || { echo "missing $BOOT"; exit 1; }
[ -f "$UBOOT" ] || { echo "missing $UBOOT"; exit 1; }

echo "MTD partitions:"
cat /proc/mtd

echo
echo "Writing at91bootstrap to /dev/mtd0 ..."
$FLASHCP -v "$BOOT" /dev/mtd0

echo "Writing U-Boot to /dev/mtd1 ..."
$FLASHCP -v "$UBOOT" /dev/mtd1

echo
echo "Done. To boot from QSPI, remove/rename BOOT.BIN on the SD FAT partition"
echo "and reboot.  The kernel/dtb are still loaded from the SD card by U-Boot."
