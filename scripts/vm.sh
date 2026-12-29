#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
project=$(pwd -P)
die() { printf 'vm: %s\n' "$*" >&2; exit 1; }
usage() { printf '%s\n' 'usage: scripts/vm.sh [disk|iso] [--network] [--kvm|--tcg]'; }
case ${1:-disk} in
  disk) media=disk; (( $# == 0 )) || shift ;;
  iso) media=iso; shift ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 64 ;;
esac
accel=auto
network=no
for flag; do
  case $flag in
    --network) network=yes;;
    --kvm) accel=kvm;;
    --tcg) accel=tcg;;
    *) usage >&2; exit 64;;
  esac
done
(( EUID != 0 )) || die 'do not launch QEMU as root'
if [[ $accel == auto ]]; then
  if [[ -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then accel=kvm; else accel=tcg; fi
fi
if [[ $accel == kvm && ! ( -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ) ]]; then die 'KVM is inaccessible; specify --tcg'; fi
fw=/usr/share/edk2/x64
for item in "$fw"/OVMF_{CODE,VARS}.4m.fd; do [[ -r $item ]] || die "missing firmware: $item"; done
for d in out out/images out/vm; do [[ ! -L $d ]] || die "symlink not allowed: $d"; done
case $media in disk) image=out/images/myos.qcow2;; iso) image=out/images/myos.iso;; esac
[[ -f $image && ! -L $image ]] || die "missing regular project image: $image"
# QEMU parses commas in -drive arguments as delimiters, including commas in paths.
[[ $project != *,* ]] || die 'commas in project path are unsupported'
mkdir -p -m 0700 -- out/vm
state=$(mktemp -d -- out/vm/run.XXXXXXXX)
trap 'rm -f -- "$state/VARS.fd" "$state/overlay.qcow2"; rmdir -- "$state"' EXIT
cp -- "$fw/OVMF_VARS.4m.fd" "$state/VARS.fd"
chmod u+rw -- "$state/VARS.fd"
args=(-machine "q35,accel=$accel" -m 4096 -smp 2 -no-user-config -nodefaults
      -display none -serial mon:stdio -boot strict=on
      -drive "if=pflash,unit=0,format=raw,readonly=on,file=$fw/OVMF_CODE.4m.fd"
      -drive "if=pflash,unit=1,format=raw,file=$state/VARS.fd")
if [[ $network == yes ]]; then
  args+=(-netdev user,id=net0,restrict=on -device virtio-net-pci,netdev=net0)
fi
case $media in
  disk)
    # The canonical base must not itself reference external files.
    python3 - "$image" <<'PY_CHECK_QCOW2'
import struct
import sys

with open(sys.argv[1], "rb") as f:
    header = f.read(104)
if len(header) < 104 or header[:4] != b"QFI\xfb":
    sys.exit("VM base is not a supported QCOW2 image")
version, offset, length = struct.unpack_from(">IQI", header, 4)
if version != 3 or offset or length or struct.unpack_from(">Q", header, 72)[0] & 4:
    sys.exit("VM base must be standalone QCOW2v3, without a backing or external data file")
PY_CHECK_QCOW2
    qemu-img create -q -f qcow2 -F qcow2 -b "$project/$image" "$state/overlay.qcow2"
    args+=(-drive "if=none,id=guest,format=qcow2,file=$state/overlay.qcow2" -device virtio-blk-pci,drive=guest,bootindex=1)
    ;;
  iso)
    args+=(-drive "if=none,id=live,format=raw,media=cdrom,readonly=on,file=$image"
           -device ich9-ahci,id=ahci -device ide-cd,drive=live,bus=ahci.0,bootindex=1)
    ;;
esac
printf 'Core OS QEMU: media=%s accel=%s network=%s, power off or use Ctrl-a x to exit\n' "$media" "$accel" "$network" >&2
qemu-system-x86_64 "${args[@]}"
