#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Boots Linux in QEMU with the real driver and app, connected to the simulated FPGA through the kernel's USB/IP support.
#
#   ./run.sh KERNEL_ROOT      a folder with boot/vmlinuz-* and lib/modules/*, from unpacked Ubuntu linux-image and linux-modules packages
#
# Build first: make in ../../driver (against the same kernel), a static release build in ../../app, and make usbip_server in ..
# Needs qemu-system, busybox-static, zstd, cpio, i2c-tools and picocom.
set -e
cd "$(dirname "$0")"
K=${1:?folder with the kernel}; ARCH=$(uname -m)
APP=${APP:-../../app/target/$ARCH-unknown-linux-gnu/release/bitjig}
R=$(mktemp -d); trap 'rm -rf "$R"' EXIT
mkdir -p "$R"/bin "$R"/proc "$R"/sys "$R"/dev "$R"/tmp "$R"/lib
cp "$(command -v busybox)" "$R"/bin/busybox
cp "$APP" "$R"/bin/bitjig; cp ../usbip_server guest.sh "$R"/bin/; cp ../../driver/bitjig.ko "$R"/lib/
for m in usbip-core vhci-hcd; do zstd -dqf "$(find "$K"/lib/modules -name "$m.ko.zst")" -o "$R"/lib/$m.ko; done
for t in i2cdetect i2cget i2cset i2ctransfer picocom; do
  p=$(command -v $t); cp "$p" "$R"/bin/
  ldd "$p" | grep -o '/[^ ]*' | while read -r l; do mkdir -p "$R$(dirname "$l")"; cp -L "$l" "$R$l"; done
done
cat > "$R"/init <<'I'
#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev; mkdir -p /dev/pts; mount -t devpts pts /dev/pts
sh /bin/guest.sh
echo; echo "guest finished"
poweroff -f
I
chmod +x "$R"/init "$R"/bin/*
(cd "$R" && find . | cpio -o -H newc --quiet | gzip -1) > initramfs.gz
case $ARCH in
  aarch64) Q="qemu-system-aarch64 -machine virt -cpu cortex-a72"; C=ttyAMA0 ;;
  *) Q="qemu-system-x86_64"; C=ttyS0 ;;
esac
[ -w /dev/kvm ] && Q="$Q -enable-kvm -cpu host"
timeout "${LIMIT:-1500}" $Q -smp 2 -m 1500 -nographic -no-reboot -kernel "$(ls "$K"/boot/vmlinuz-*)" -initrd initramfs.gz \
  -append "console=$C loglevel=5 panic=-1 oops=panic rdinit=/init" < /dev/null | tee log.txt
grep -q "guest finished" log.txt && grep -q " 0 failed" log.txt && ! grep -qE "BUG:|WARNING:|Oops|Call trace" log.txt
