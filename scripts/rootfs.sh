#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/image-common.sh"
need pacstrap pacman-key unshare systemctl flock
namespace true || die 'subordinate-ID user/mount namespace unavailable'
prepare
exec 9<out
flock -n 9 || die 'another rootfs build is running'
[[ ! -e out/rootfs && ! -L out/rootfs ]] || die 'out/rootfs already exists; move it aside before rebuilding'
pacman_config "$work/pacman.conf"
root="$work/tree"
mkdir -m 0755 -- "$root"
namespace install -D -m 0644 -- "$project/initramfs/90-core-vm.conf" "$root/etc/mkinitcpio.conf.d/90-core-vm.conf"
mapfile -t packages < <(package_list)
pacstrap -N -G -M -C "$work/pacman.conf" -- "$root" "${packages[@]}"
namespace bash -c '
  set -eu
  overlay=$1
  root=$2
  for file in etc/os-release etc/hostname etc/locale.conf; do
    install -D -m 0644 -T -- "$overlay/$file" "$root/$file"
  done
  systemctl --root="$root" enable NetworkManager.service systemd-timesyncd.service
  if [[ -f "$root/usr/lib/systemd/system/myosd.service" ]]; then
    systemctl --root="$root" enable myosd.service
  fi
  # systemd must create a unique ID inside each independent installation.
  rm -f -- "$root/etc/machine-id"
  install -m 0444 /dev/null "$root/etc/machine-id"
' _ "$project/rootfs/overlay" "$root"
namespace pacman --root "$root" -Q | LC_ALL=C sort > "$work/packages.lock"
mv -T -- "$root" out/rootfs
mv -T -- "$work/packages.lock" out/images/rootfs-packages.lock
printf 'Built %s/out/rootfs (Arch %s; runtime included: %s).\n' "$project" "$snapshot" "$include_runtime"
