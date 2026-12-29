#!/usr/bin/env bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
die() { printf 'demo-boot: %s\n' "$*" >&2; exit 1; }
(( EUID != 0 )) || die 'do not run QEMU as host root'
case ${1:---tcg} in
  --tcg) accel=tcg;;
  --kvm) accel=kvm; [[ -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ]] || die 'KVM unavailable; use --tcg';;
  *) die 'usage: scripts/demo-boot.sh [--tcg|--kvm] [--package-test-iso FILE]';;
esac
if (( $# > 0 )); then shift; fi
project=$(pwd -P)
artifact_name=${MYOS_DEMO_ARTIFACT_NAME-current}
[[ $artifact_name =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$ ]] || die 'invalid demo artifact name'
case $artifact_name in uefi|uefi-persistent|desktop|desktop-persistent) die 'reserved demo artifact name';; esac
extra=()
package_flag=
if (( $# != 0 )); then
  [[ $# == 2 && $1 == --package-test-iso ]] || die 'expected --package-test-iso with one file'
  [[ -d out/package-test && ! -L out/package-test ]] || die 'missing project package-test directory'
  [[ -f $2 && ! -L $2 ]] || die 'package-test ISO must be a regular file'
  fixture=$(realpath -e -- "$2")
  [[ $fixture == "$project/out/package-test/"*.iso && $fixture != *,* ]] || die 'package-test ISO must be under project out/package-test/'
  extra=(-drive "if=none,id=fixture,format=raw,media=cdrom,readonly=on,file=$fixture"
         -device ich9-ahci,id=fixtureahci -device ide-cd,drive=fixture,bus=fixtureahci.0)
  package_flag=' myos.package-test=1'
fi
[[ $project != *,* ]] || die 'project path cannot contain commas'
for dir in out out/demo "out/demo/$artifact_name"; do
  [[ -d $dir && ! -L $dir ]] || die 'run scripts/demo-image.sh before boot'
done
artifact="$project/out/demo/$artifact_name"
for file in root.raw vmlinuz initramfs.img SHA256SUM; do
  [[ -f $artifact/$file && ! -L $artifact/$file ]] || die "missing locally built $file"
done
( cd -- "$artifact"; sha256sum --strict -c SHA256SUM ) >&2
work=$(mktemp -d -- "$project/out/demo/boot.XXXXXXXX")
trap 'rm -f -- "$work/session.qcow2"; rmdir -- "$work"' EXIT
qemu-img create -q -f qcow2 -F raw -b "$artifact/root.raw" "$work/session.qcow2"
printf 'Core OS demo: %s, disposable root shell on serial, no network or host devices\n' "$accel" >&2
qemu-system-x86_64 -machine "q35,accel=$accel" -m 2048 -smp 2 -no-user-config \
  -nodefaults -display none -serial mon:stdio -nic none -no-reboot \
  -kernel "$artifact/vmlinuz" -initrd "$artifact/initramfs.img" \
  -append "root=/dev/vda rootfstype=btrfs rw console=ttyS0,115200n8 systemd.show_status=1 myos.demo=1$package_flag" \
  -drive "if=none,id=guest,format=qcow2,file=$work/session.qcow2" \
  -device virtio-blk-pci,drive=guest "${extra[@]}"
