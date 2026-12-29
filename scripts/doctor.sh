#!/usr/bin/env bash
set -uo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
mode=${1:-all}
status=0
need() {
  local cmd
  for cmd; do
    if command -v "$cmd" >/dev/null; then printf 'ok       %s\n' "$cmd"
    else printf 'missing  %s\n' "$cmd"; status=1; fi
  done
}
os_id=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')
os_like=$(sed -n 's/^ID_LIKE=//p' /etc/os-release | tr -d '"')
printf 'host: %s (%s)\n' "$os_id" "$(uname -m)"
case " $os_id $os_like " in *' arch '*) ;; *) echo 'requires an Arch-based host'; status=1;; esac
if [[ $(uname -m) != x86_64 ]]; then echo 'requires x86_64'; status=1; fi
case $mode in
  all|native|images|vm) ;;
  *) echo 'usage: scripts/doctor.sh [all|native|images|vm]' >&2; exit 64;;
esac
df -hP .
if [[ $mode == all || $mode == images ]]; then
  available_kb=$(df -Pk . | awk 'NR==2 {print $4}')
  if [[ ! $available_kb =~ ^[0-9]+$ ]] || (( available_kb < 15 * 1024 * 1024 )); then
    echo "image build requires at least 15 GiB free"
    status=1
  fi
fi
if [[ $mode == all || $mode == native ]]; then need git make rustc cargo gcc python3 dbus-daemon dbus-run-session busctl timeout; fi
if [[ $mode == all || $mode == vm || $mode == images ]]; then
  need qemu-system-x86_64 qemu-img python3
  for fw in OVMF_CODE OVMF_VARS; do
    path=/usr/share/edk2/x64/$fw.4m.fd
    if [[ -r $path ]]; then printf 'ok       %s\n' "$path"
    else printf 'missing  %s\n' "$path"; status=1; fi
  done
  if [[ -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then echo 'KVM device accessible'; else echo 'KVM unavailable: use TCG'; fi
fi
if [[ $mode == all || $mode == images ]]; then
  need pacstrap mkarchiso systemd-nspawn mkinitcpio unshare newuidmap newgidmap sfdisk mke2fs e2fsck mkfs.fat mcopy mmd pacman-key pacman-conf uuidgen flock
  if command -v unshare >/dev/null; then
    if ! unshare --map-auto --map-root-user --mount -- true; then
      echo 'blocked: subordinate-ID user/mount namespaces (no automatic sudo fallback)'
      status=1
    fi
  fi
fi
exit "$status"
