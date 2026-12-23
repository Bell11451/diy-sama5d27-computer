#!/bin/bash
# Assemble a bootable SD card image for the DIY SAMA5D27 board.
#
# Layout (MBR, 512-byte sectors):
#   1 MiB  - 65 MiB : FAT32, first partition, contains BOOT.BIN,
#                     u-boot.bin, zImage and the board DTB.
#   65 MiB - end    : ext4 rootfs.
#
# The SAMA5D2 ROM code looks for BOOT.BIN in the first FAT partition.
# at91bootstrap then loads u-boot.bin from the same FAT partition.
#
# Usage: make-sdcard.sh [--without-bootbin]
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ART="$ROOT/artifacts"
ROOTFS_IMG=${ROOTFS_IMG:-$ART/rootfs.ext4}
IMG=${OUT_IMG:-$ART/sdcard.img}
BOOT_IMG="$ART/boot.vfat"
FAT_MIB=64
FAT_START_MIB=1
ROOTFS_START_MIB=$((FAT_START_MIB + FAT_MIB))
WITH_BOOTBIN=1

if [ "${1:-}" = "--without-bootbin" ]; then
	WITH_BOOTBIN=0
fi

for f in u-boot.bin zImage at91-sama5d27_diy.dtb; do
	[ -f "$ART/$f" ] || { echo "missing $ART/$f" >&2; exit 1; }
done
[ -f "$ROOTFS_IMG" ] || { echo "missing $ROOTFS_IMG" >&2; exit 1; }
if [ "$WITH_BOOTBIN" = 1 ]; then
	[ -f "$ART/BOOT.BIN" ] || { echo "missing $ART/BOOT.BIN" >&2; exit 1; }
fi

rm -f "$IMG" "$BOOT_IMG"

# Build the FAT boot partition as a standalone file first.  This avoids
# mtools extending the FAT filesystem over the rootfs area of the disk.
truncate -s "${FAT_MIB}M" "$BOOT_IMG"
mformat -i "$BOOT_IMG" -F -v BOOT ::

files=(u-boot.bin zImage at91-sama5d27_diy.dtb at91bootstrap-qspi.bin)
[ "$WITH_BOOTBIN" = 1 ] && files=(BOOT.BIN "${files[@]}")
mcopy -i "$BOOT_IMG" "${files[@]/#/$ART/}" ::

# Round the rootfs partition up to a whole MiB.
ROOTFS_BYTES=$(stat -c%s "$ROOTFS_IMG")
ROOTFS_MIB=$(( (ROOTFS_BYTES + 1048575) / 1048576 ))
TOTAL_MIB=$((ROOTFS_START_MIB + ROOTFS_MIB))

truncate -s "${TOTAL_MIB}M" "$IMG"

# MBR: partition 1 = FAT32 LBA (0x0c), bootable; partition 2 = Linux (0x83).
sfdisk --no-reread --no-tell-kernel "$IMG" >/dev/null <<EOF
label: dos
label-id: 0x5a5a5a5a
unit: sectors

start=$((FAT_START_MIB * 2048)), size=$((FAT_MIB * 2048)), type=c, bootable
start=$((ROOTFS_START_MIB * 2048)), size=$((ROOTFS_MIB * 2048)), type=83
EOF

dd if="$BOOT_IMG" of="$IMG" bs=1M seek="$FAT_START_MIB" conv=notrunc status=none
dd if="$ROOTFS_IMG" of="$IMG" bs=1M seek="$ROOTFS_START_MIB" conv=notrunc status=none
rm -f "$BOOT_IMG"
sync

echo "created $IMG (${TOTAL_MIB} MiB)"
echo "  p1 FAT32  ${FAT_START_MIB}-$((FAT_START_MIB + FAT_MIB)) MiB"
echo "  p2 ext4   ${ROOTFS_START_MIB}-${TOTAL_MIB} MiB"
if [ "$WITH_BOOTBIN" = 1 ]; then
	echo "  BOOT.BIN included: ROM will boot from SD (SDMMC1)."
else
	echo "  BOOT.BIN omitted: ROM will fall through to QSPI1 (if programmed)."
fi
