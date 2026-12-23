#!/bin/bash
#
# Build an Alpine Linux 3.24 armv7 rootfs and SD image for the DIY SAMA5D27
# board.  This keeps the existing Buildroot image untouched.
#
# Prerequisite (one-time, needs root):
#
#   sudo apt install -y qemu-user-binfmt
#
# The script itself does NOT need root.  It uses user namespaces
# ("unshare -r") to chroot into the ARM rootfs, and fakeroot to create the
# ext4 image with root-owned files.
#
# Kernel/DTB/U-Boot/at91bootstrap are taken from artifacts/; this script only
# replaces the root filesystem.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ALPINE="$ROOT/alpine"
ROOTFS="$ALPINE/rootfs"
MINI="$ALPINE/alpine-minirootfs-3.24.2-armv7.tar.gz"
MINI_URL=${ALPINE_MINIROOTFS_URL:-https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/armv7/alpine-minirootfs-3.24.2-armv7.tar.gz}
MINI_SHA256=5552f1ef2398cee46ef2cf733f8f1258f39a77ad065dfd47282fc0df9fe1976c
ART="$ROOT/artifacts"
OUT_IMG="$ART/sdcard-alpine.img"
ROOTFS_IMG="$ALPINE/alpine-rootfs.ext4"

if [ ! -e /proc/sys/fs/binfmt_misc/qemu-arm ]; then
	echo "qemu-arm binfmt is not registered." >&2
	echo "Install it first: sudo apt install -y qemu-user-binfmt" >&2
	exit 1
fi

for f in BOOT.BIN u-boot.bin zImage at91-sama5d27_diy.dtb; do
	[ -f "$ART/$f" ] || { echo "missing $ART/$f" >&2; exit 1; }
done

if [ ! -f "$MINI" ]; then
	echo "==> downloading Alpine minirootfs"
	curl -fSL "$MINI_URL" -o "$MINI"
fi
echo "$MINI_SHA256  $MINI" | sha256sum -c -

echo "==> extracting Alpine minirootfs"
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"
tar xzf "$MINI" -C "$ROOTFS"

echo "==> applying board overlay"
cp -a "$ALPINE/overlay/." "$ROOTFS/"
chmod +x "$ROOTFS/etc/init.d/expand-rootfs" \
	 "$ROOTFS/usr/local/sbin/expand-rootfs"
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"

# apk package scripts occasionally write to /dev/null, /dev/urandom.
# We cannot mknod in a user namespace, so use regular files for the build;
# they are removed afterwards and devtmpfs provides real nodes at boot.
: > "$ROOTFS/dev/null"
: > "$ROOTFS/dev/zero"
head -c 1024 /dev/urandom > "$ROOTFS/dev/urandom"
chmod 666 "$ROOTFS/dev/null" "$ROOTFS/dev/zero" "$ROOTFS/dev/urandom"

echo "==> installing Alpine packages"
set +e
unshare -r sh -c "chroot '$ROOTFS' /bin/sh -c '
apk update
apk add --no-progress \
	alpine-base \
	openssh \
	ifupdown-ng \
	avahi avahi-tools dbus \
	e2fsprogs sfdisk shadow \
	cups cups-filters \
	python3 py3-pip \
	chrony nano curl htop
'"
rc=$?
set -e
# apk returns 4 when it only has ownership warnings from the chroot.
if [ "$rc" -ne 0 ] && [ "$rc" -ne 4 ]; then
	echo "apk add failed with exit code $rc" >&2
	exit "$rc"
fi
unshare -r sh -c "chroot '$ROOTFS' /bin/sh -c '
for p in openssh cups avahi dbus python3 sfdisk e2fsprogs shadow; do
	apk info -e \"\$p\" >/dev/null || { echo \"missing package: \$p\"; exit 1; }
done
'"

echo "==> configuring services and accounts"
unshare -r sh -c "chroot '$ROOTFS' /bin/sh -c '
set -e
# Base sysinit services.  The minirootfs ships no runlevel links and we do
# not run setup-alpine, so without these /dev/pts, /dev/shm and /sys are
# never mounted.  sshd then fails with
# \"PTY allocation request failed on channel 0\" and first-boot rootfs
# expansion cannot read /sys/class/block.
rc-update add devfs sysinit || true
rc-update add dmesg sysinit || true
rc-update add mdev sysinit || true
rc-update add hwdrivers sysinit || true
rc-update add procfs sysinit || true
rc-update add sysfs sysinit || true

rc-update add hostname boot || true
rc-update add networking boot || true
rc-update add sshd default || true
rc-update add dbus default || true
rc-update add avahi-daemon default || true
rc-update add cupsd default || true
rc-update add chronyd default || true
rc-update add expand-rootfs default || true

if command -v chpasswd >/dev/null 2>&1; then
	echo \"root:root\" | chpasswd
else
	echo \"WARN: set the root password on the console\"
fi

sed -i \"s/^#*PermitRootLogin.*/PermitRootLogin yes/\" /etc/ssh/sshd_config
grep -q \"^PermitRootLogin\" /etc/ssh/sshd_config || echo \"PermitRootLogin yes\" >> /etc/ssh/sshd_config
grep -q \"^PasswordAuthentication\" /etc/ssh/sshd_config || echo \"PasswordAuthentication yes\" >> /etc/ssh/sshd_config

sed -i \"s/^Listen localhost:631/Listen 0.0.0.0:631/\" /etc/cups/cupsd.conf || true
grep -q \"^Listen 0.0.0.0:631\" /etc/cups/cupsd.conf || echo \"Listen 0.0.0.0:631\" >> /etc/cups/cupsd.conf
sed -i \"/Order allow,deny/a\\  Allow all\" /etc/cups/cupsd.conf || true
sed -i \"/Order deny,allow/a\\  Allow all\" /etc/cups/cupsd.conf || true
'"

# Make sure the sysinit links really exist; without devfs there is no
# /dev/pts, which breaks interactive SSH.
for svc in devfs mdev hwdrivers sysfs; do
	[ -L "$ROOTFS/etc/runlevels/sysinit/$svc" ] || {
		echo "missing sysinit service: $svc" >&2
		exit 1
	}
done

# The build host's resolv.conf is only for apk.  The board gets DHCP
# DNS; keep public resolvers as a fallback.
printf 'nameserver 223.5.5.5\nnameserver 1.1.1.1\n' > "$ROOTFS/etc/resolv.conf"

echo "==> cleaning build artifacts"
rm -f "$ROOTFS/dev/null" "$ROOTFS/dev/zero" "$ROOTFS/dev/urandom"
rm -rf "$ROOTFS/var/cache/apk/"* "$ROOTFS/tmp/"*
# Some Alpine setuid helpers are execute-only; make them readable so the
# unprivileged mke2fs can copy them into the image.
find "$ROOTFS" -type f ! -perm -u+r -exec chmod u+r {} +

echo "==> creating ext4 rootfs image"
rm -f "$ROOTFS_IMG"
used=$(du -sm "$ROOTFS" | awk '{print $1}')
size=$(( (used * 2 + 63) / 64 * 64 ))
[ "$size" -lt 512 ] && size=512
echo "    rootfs used: ${used} MiB, image size: ${size} MiB"
fakeroot sh -c "chown -R 0:0 '$ROOTFS'; mke2fs -q -t ext4 -F -L alpine -d '$ROOTFS' '$ROOTFS_IMG' ${size}M"

echo "==> assembling SD image"
ROOTFS_IMG="$ROOTFS_IMG" OUT_IMG="$OUT_IMG" "$ROOT/scripts/make-sdcard.sh"

echo
echo "Alpine image: $OUT_IMG"
ls -lh "$OUT_IMG" "$ROOTFS_IMG"
