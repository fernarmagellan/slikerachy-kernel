#!/usr/bin/env bash
source "$(dirname -- "${BASH_SOURCE[0]}")/image-common.sh"
need mkarchiso pacstrap unshare pacman-key pacman-conf sha256sum flock
namespace true || die 'subordinate-ID user/mount namespace unavailable'
releng=/usr/share/archiso/configs/releng/profiledef.sh
[[ -r $releng ]] && grep -q "['\"]uefi.systemd-boot['\"]" "$releng" || die 'requires the current Archiso profile format (uefi.systemd-boot)'
prepare
exec 9<out
flock -n 9 || die 'another image build is running'
profile="$work/profile"
mkdir -- "$profile"
cp -a -- iso/profiledef.sh iso/efiboot "$profile/"
mkdir -p -- "$profile/airootfs/etc/mkinitcpio.conf.d" "$profile/airootfs/etc/systemd/system/multi-user.target.wants"
for file in os-release hostname locale.conf; do
  install -m 0644 -- "rootfs/overlay/etc/$file" "$profile/airootfs/etc/$file"
done
install -m 0644 -- iso/mkinitcpio.conf "$profile/airootfs/etc/mkinitcpio.conf.d/90-core-live.conf"
pacman_config "$profile/pacman.conf"
for unit in NetworkManager.service systemd-timesyncd.service; do
  ln -s "/usr/lib/systemd/system/$unit" "$profile/airootfs/etc/systemd/system/multi-user.target.wants/$unit"
done
if [[ $include_runtime == yes ]]; then
  ln -s /usr/lib/systemd/system/myosd.service "$profile/airootfs/etc/systemd/system/multi-user.target.wants/myosd.service"
fi
if pacman-conf CacheDir | grep -Fxq -- "$work/cache"; then die 'project cache unexpectedly matches host pacman cache'; fi
{ package_list; printf '%s\n' mkinitcpio-archiso; } > "$profile/packages.x86_64"
mkdir -- "$work/artifacts"
if [[ -z ${SOURCE_DATE_EPOCH:-} ]]; then
  SOURCE_DATE_EPOCH=$(date -u -d "${snapshot//\//-}" +%s)
fi
export SOURCE_DATE_EPOCH
mkarchiso -v -w "$work/archiso" -o "$work/artifacts" "$profile"
output="$work/artifacts/myos-0.1-x86_64.iso"
[[ -s $output && ! -L $output ]] || die 'expected ISO artifact was not built'
mv -T -- "$output" out/images/myos.iso
( cd out/images; sha256sum myos.iso ) > "$work/myos.iso.sha256"
mv -T -- "$work/myos.iso.sha256" out/images/myos.iso.sha256
printf 'Built %s/out/images/myos.iso (runtime included: %s).\n' "$project" "$include_runtime"
