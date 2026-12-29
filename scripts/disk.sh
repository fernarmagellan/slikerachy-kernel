#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/image-common.sh"
need unshare mke2fs e2fsck mkfs.fat mmd mcopy sfdisk qemu-img sha256sum uuidgen flock
namespace true || die 'subordinate-ID user/mount namespace unavailable'
[[ -d out/rootfs && ! -L out/rootfs ]] || die 'run make rootfs first'
flavor=${MYOS_DEFAULT_KERNEL:-linux}
case $flavor in linux|linux-lts) ;; *) die 'expected MYOS_DEFAULT_KERNEL=linux or linux-lts';; esac
prepare
exec 9<out
flock -n 9 || die 'another disk build is running'
# Only newly created regular files under the unique build directory are formatted.
root="$work/tree"
raw="$work/disk.raw"
esp="$work/esp.raw"
ext="$work/root.ext4"
rootuuid=$(uuidgen)
espid=4D594F53
namespace cp -a --reflink=auto -- out/rootfs "$root"
bootdir="$root/boot"
for f in vmlinuz-linux vmlinuz-linux-lts initramfs-linux.img initramfs-linux-lts.img; do
  [[ -f $bootdir/$f && ! -L $bootdir/$f ]] || die "rootfs missing /boot/$f"
done
for loader in "$root/usr/lib/systemd/boot/efi/systemd-bootx64.efi"; do
  [[ -f $loader && ! -L $loader ]] || die 'rootfs missing systemd-boot EFI binary'
done
namespace bash -c '
  set -eu
  root=$1
  rootuuid=$2
  espid=$3
  printf "UUID=%s / ext4 defaults 0 1\nUUID=%s-%s /boot vfat umask=0077 0 2\n" \
    "$rootuuid" "${espid:0:4}" "${espid:4:4}" > "$root/etc/fstab"
' _ "$root" "$rootuuid" "$espid"
truncate -s 512M -- "$esp"
mkfs.fat --invariant -F 32 -i "$espid" -n MYOSBOOT "$esp"
mmd -i "$esp" ::/EFI ::/EFI/BOOT ::/loader ::/loader/entries
mcopy -i "$esp" "$loader" ::/EFI/BOOT/BOOTX64.EFI
sed "s/^default .*/default myos-$flavor.conf/" boot/loader.conf > "$work/loader.conf"
mcopy -i "$esp" "$work/loader.conf" ::/loader/loader.conf
for flavor in linux linux-lts; do
  mcopy -i "$esp" "$bootdir/vmlinuz-$flavor" "$bootdir/initramfs-$flavor.img" ::/
  {
    printf 'title Core OS (%s)\nlinux /vmlinuz-%s\ninitrd /initramfs-%s.img\n' "$flavor" "$flavor" "$flavor"
    printf 'options root=UUID=%s rw console=tty0 console=ttyS0,115200n8\n' "$rootuuid"
  } > "$work/myos-$flavor.conf"
  mcopy -i "$esp" "$work/myos-$flavor.conf" ::/loader/entries/
done
# Do not duplicate /boot in root; the ESP is mounted there by the guest.
namespace bash -c 'find "$1" -mindepth 1 -maxdepth 1 -exec rm -rf -- "{}" +' _ "$bootdir"
root_mib=8192
truncate -s "${root_mib}M" -- "$ext"
namespace mke2fs -q -F -t ext4 -U "$rootuuid" -L MYOSROOT -d "$root" "$ext"
e2fsck -fn "$ext"
truncate -s "$((1 + 512 + root_mib + 1))M" -- "$raw"
sfdisk --no-reread --no-tell-kernel --wipe never --wipe-partitions never "$raw" <<EOF2
label: gpt
unit: sectors
start=2048, size=1048576, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=EFI
start=1050624, size=$((root_mib * 2048)), type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="CoreOS"
EOF2
dd if="$esp" of="$raw" bs=1M seek=1 conv=notrunc,sparse status=none
dd if="$ext" of="$raw" bs=1M seek=513 conv=notrunc,sparse status=none
sfdisk --verify "$raw"
qemu-img convert -f raw -O qcow2 "$raw" "$work/myos.qcow2"
qemu-img check -f qcow2 "$work/myos.qcow2"
mv -T -- "$work/myos.qcow2" out/images/myos.qcow2
( cd out/images; sha256sum myos.qcow2 ) > "$work/myos.qcow2.sha256"
mv -T -- "$work/myos.qcow2.sha256" out/images/myos.qcow2.sha256
printf 'Built %s/out/images/myos.qcow2. Boot validation is a separate step.\n' "$project"
