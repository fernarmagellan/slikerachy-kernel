#!/usr/bin/env bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
project=$(pwd -P)
die() { printf 'uefi-boot: %s\n' "$*" >&2; exit 1; }
(( EUID != 0 )) || die 'do not launch QEMU as host root'
accel=tcg
persistent=no
for flag; do
  case $flag in
    --tcg) accel=tcg;;
    --kvm) accel=kvm;;
    --persistent) persistent=yes;;
    *) die 'usage: scripts/demo-uefi-boot.sh [--tcg|--kvm] [--persistent]';;
  esac
done
if [[ $accel == kvm ]]; then [[ -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ]] || die 'KVM unavailable; use --tcg'; fi
[[ $project != *,* ]] || die 'project path cannot contain commas'
for dir in out out/demo out/demo/uefi; do [[ -d $dir && ! -L $dir ]] || die 'build the UEFI disk first'; done
image="$project/out/demo/uefi/myos-uefi.qcow2"
[[ -f $image && ! -L $image ]] || die 'missing locally built disk'
( cd out/demo/uefi; sha256sum --strict -c SHA256SUM ) >&2
fw=/usr/share/edk2/x64
[[ -r "$fw/OVMF_CODE.4m.fd" && -r "$fw/OVMF_VARS.4m.fd" ]] || die 'missing official OVMF files'
if [[ $persistent == yes ]]; then
  work="$project/out/demo/uefi-persistent"
  [[ ! -L $work && ( ! -e $work || -d $work ) ]] || die 'unsafe persistent overlay directory'
  mkdir -p -- "$work"
  exec 9<"$work"
  flock -n 9 || die 'persistent overlay already in use'
else
  work=$(mktemp -d -- "$project/out/demo/uefi-boot.XXXXXXXX")
  trap 'rm -f -- "$work/VARS.fd" "$work/session.qcow2"; rmdir -- "$work"' EXIT
fi
for path in "$work/VARS.fd" "$work/session.qcow2"; do
  [[ ! -L $path && ( ! -e $path || -f $path ) ]] || die "unsafe guest file: $path"
done
if [[ ! -f $work/VARS.fd ]]; then
  cp -- "$fw/OVMF_VARS.4m.fd" "$work/VARS.fd"
  chmod u+rw -- "$work/VARS.fd"
fi
if [[ ! -f $work/session.qcow2 ]]; then
  qemu-img create -q -f qcow2 -F qcow2 -b "$image" "$work/session.qcow2"
fi
printf 'Core OS UEFI: %s, network off, persistent overlay: %s; Ctrl-a x exits QEMU\n' "$accel" "$persistent" >&2
qemu-system-x86_64 -machine "q35,accel=$accel" -m 2048 -smp 2 -no-user-config \
  -nodefaults -display none -serial mon:stdio -nic none -no-reboot -boot strict=on \
  -drive "if=pflash,unit=0,format=raw,readonly=on,file=$fw/OVMF_CODE.4m.fd" \
  -drive "if=pflash,unit=1,format=raw,file=$work/VARS.fd" \
  -drive "if=none,id=guest,format=qcow2,file=$work/session.qcow2" \
  -device virtio-blk-pci,drive=guest,bootindex=1
