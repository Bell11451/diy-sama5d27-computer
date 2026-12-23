#!/bin/bash
# Copy the board DTS/defconfig files into the Linux and U-Boot trees and
# make sure the DTB is listed in the corresponding Makefile.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${SRC:-$ROOT/src}
LINUX="$SRC/linux-7.2.11"
UBOOT="$SRC/u-boot-2026.10"
BUILDROOT="$SRC/buildroot-2026.08"
LDTS="$LINUX/arch/arm/boot/dts/microchip"
UDTS="$UBOOT/arch/arm/dts"

[ -d "$LINUX" ] && [ -d "$UBOOT" ] || {
	echo "source trees not found under $SRC" >&2
	exit 1
}

install -m644 "$ROOT/board/diy-sama5d27/dts/at91-sama5d27_diy.dts" "$LDTS/"
install -m644 "$ROOT/board/diy-sama5d27/linux/diy_sama5d27_defconfig" \
	"$LINUX/arch/arm/configs/"
install -m644 "$ROOT/board/diy-sama5d27/uboot/at91-sama5d27_diy.dts" "$UDTS/"
install -m644 "$ROOT/board/diy-sama5d27/uboot/sama5d27_diy_mmc1_defconfig" \
	"$UBOOT/configs/"
install -m644 "$ROOT/board/diy-sama5d27/buildroot/diy_sama5d27_defconfig" \
	"$BUILDROOT/configs/"

# Local patch: let the MMC block layer drive the disk-activity LED trigger.
# (The trigger is otherwise only wired to libata.)
if ! grep -q 'ledtrig_disk_activity' "$LINUX/drivers/mmc/core/block.c"; then
	python3 - "$LINUX/drivers/mmc/core/block.c" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("#include <linux/fs.h>\n",
              "#include <linux/fs.h>\n#include <linux/leds.h>\n", 1)
s = s.replace("\tcase MMC_ISSUE_ASYNC:\n",
              "\tcase MMC_ISSUE_ASYNC:\n"
              "\t\tif (req_op(req) == REQ_OP_READ || req_op(req) == REQ_OP_WRITE)\n"
              "\t\t\tledtrig_disk_activity(req_op(req) == REQ_OP_WRITE);\n\n", 1)
open(p, "w").write(s)
PY
fi
if ! grep -q 'depends on ATA || MMC' "$LINUX/drivers/leds/trigger/Kconfig"; then
	sed -i '/config LEDS_TRIGGER_DISK/,/help/ s/depends on ATA/depends on ATA || MMC/' \
		"$LINUX/drivers/leds/trigger/Kconfig"
fi

python3 - "$LDTS/Makefile" "$UDTS/Makefile" <<'PY'
import sys

linux_mk, uboot_mk = sys.argv[1], sys.argv[2]

def ensure(path, anchor, newline):
    with open(path) as f:
        lines = f.readlines()
    if any(newline.strip() in l for l in lines):
        return
    out = []
    for l in lines:
        out.append(l)
        if anchor in l:
            out.append(newline)
    with open(path, "w") as f:
        f.writelines(out)

ensure(linux_mk, "at91-sama5d27_som1_ek.dtb",
       "\tat91-sama5d27_diy.dtb \\\n")
ensure(uboot_mk, "at91-sama5d27_som1_ek.dtb",
       "\tat91-sama5d27_diy.dtb       \\\n")
PY

echo "board files installed in $LINUX, $UBOOT and $BUILDROOT"
