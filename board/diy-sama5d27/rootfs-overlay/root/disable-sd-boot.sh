#!/bin/sh
# Rename BOOT.BIN on the SD FAT partition so the ROM falls through to QSPI1.
set -e

mnt=/mnt/sdboot
mkdir -p "$mnt"
mount /dev/mmcblk1p1 "$mnt"

if [ -f "$mnt/BOOT.BIN" ]; then
	mv "$mnt/BOOT.BIN" "$mnt/BOOT.BIN.sd"
	echo "renamed BOOT.BIN -> BOOT.BIN.sd"
else
	echo "BOOT.BIN not present (already QSPI boot?)"
fi

sync
umount "$mnt"
echo "Reboot to boot from QSPI."
