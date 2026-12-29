#!/usr/bin/env bash
set -euo pipefail
umask 077
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
accel=${1:---tcg}
(( $# <= 1 )) || { printf 'usage: %s [--tcg|--kvm]\n' "$0" >&2; exit 64; }
case "$accel" in
  --tcg) accel=tcg;;
  --kvm) accel=kvm;;
  *) printf 'usage: %s [--tcg|--kvm]\n' "$0" >&2; exit 64;;
esac
if [[ $accel == kvm && ! ( -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ) ]]; then
  echo "BLOCKED: KVM not accessible in this execution profile" >&2; exit 1
fi
kernel="/usr/lib/modules/$(uname -r)/vmlinuz"
if [[ ! -f "$kernel" || ! -r "$kernel" ]]; then
  printf 'BLOCKED: no readable kernel image at %s\n' "$kernel" >&2
  exit 1
fi
for tool in gcc cpio qemu-system-x86_64 timeout; do
  command -v "$tool" >/dev/null || { printf 'BLOCKED: missing %s\n' "$tool" >&2; exit 1; }
done
out=$(cd -- "$here/../.." && pwd -P)/out
[[ ! -L $out ]] || { echo 'BLOCKED: unsafe output symlink' >&2; exit 1; }
mkdir -p -- "$out"
work=$(mktemp -d "$out/early-boot.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -- "$work/root" "$work/root/dev" "$work/root/proc"
gcc -Wall -Wextra -Werror -static -Os -o "$work/root/init" "$here/early_boot.c"
(cd -- "$work/root" && printf '%s\0' init dev proc | cpio --null --quiet -o -H newc) >"$work/initramfs.cpio"
if ! timeout -k 3s 120s qemu-system-x86_64 \
  -nodefaults -machine "q35,accel=$accel" -m 512 -display none -serial stdio -monitor none \
  -nic none -no-reboot -kernel "$kernel" -initrd "$work/initramfs.cpio" \
  -append 'console=ttyS0 quiet panic=1 rdinit=/init' >"$work/serial.log" 2>&1; then
  cat -- "$work/serial.log" >&2
  exit 1
fi
tr -d '\r' <"$work/serial.log" | grep -Fx 'MYOS_EARLY_BOOT_PASS: pid=1 proc=ok serial=ok'
printf 'PASS: direct kernel boot via QEMU %s (%s); no disk or network\n' "${accel^^}" "$(uname -r)"
printf 'NOT TESTED: Core OS rootfs, UEFI, ISO, systemd, or installed services\n'
