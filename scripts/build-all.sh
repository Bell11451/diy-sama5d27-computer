#!/bin/bash
# Build at91bootstrap, U-Boot, the mainline Linux kernel and the Buildroot
# root filesystem, then assemble an SD card image.
#
# Set http_proxy/https_proxy if your network needs a proxy, e.g.:
#   export http_proxy=http://127.0.0.1:7897
#   export https_proxy=http://127.0.0.1:7897
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${SRC:-$ROOT/src}
ART="$ROOT/artifacts"
CROSS=${CROSS_COMPILE:-arm-linux-gnueabihf-}
JOBS=${JOBS:-$(nproc)}

mkdir -p "$ART"

echo "==> Installing board DTS/defconfig files"
"$ROOT/scripts/install-board-files.sh"

echo "==> at91bootstrap (SD/MMC1 variant)"
cd "$SRC/at91bootstrap-4.0.13"
make mrproper >/dev/null
make sama5d27_som1_eksd1_uboot_defconfig >/dev/null
make CROSS_COMPILE="$CROSS" -j"$JOBS"
cp build/binaries/sama5d2-sdcardboot-uboot-4.0.13.bin "$ART/BOOT.BIN"

echo "==> at91bootstrap (QSPI1 variant, for later QSPI boot)"
make mrproper >/dev/null
make sama5d27_som1_ekqspi_uboot_defconfig >/dev/null
make CROSS_COMPILE="$CROSS" -j"$JOBS"
cp build/binaries/sama5d2-dataflashboot-uboot-4.0.13.bin "$ART/at91bootstrap-qspi.bin"

echo "==> U-Boot"
cd "$SRC/u-boot-2026.10"
make mrproper >/dev/null
make sama5d27_diy_mmc1_defconfig >/dev/null
make CROSS_COMPILE="$CROSS" -j"$JOBS"
cp u-boot.bin "$ART/u-boot.bin"

echo "==> Linux kernel"
cd "$SRC/linux-7.2.11"
make ARCH=arm CROSS_COMPILE="$CROSS" diy_sama5d27_defconfig >/dev/null
make ARCH=arm CROSS_COMPILE="$CROSS" -j"$JOBS" zImage dtbs
cp arch/arm/boot/zImage "$ART/zImage"
cp arch/arm/boot/dts/microchip/at91-sama5d27_diy.dtb "$ART/at91-sama5d27_diy.dtb"

echo "==> Buildroot rootfs"
cd "$SRC/buildroot-2026.08"
make diy_sama5d27_defconfig >/dev/null
make -j"$JOBS"
cp output/images/rootfs.ext4 "$ART/rootfs.ext4"

echo "==> SD card image"
"$ROOT/scripts/make-sdcard.sh"

echo
echo "Artifacts in $ART:"
ls -lh "$ART"
