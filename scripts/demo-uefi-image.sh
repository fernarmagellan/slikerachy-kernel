#!/usr/bin/env bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
project=$(pwd -P)
base_name=${MYOS_DEMO_ARTIFACT_NAME:-current}
[[ $base_name =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$ ]] || { printf "%s\n" "invalid verified base name" >&2; exit 64; }
base="$project/out/demo/$base_name"
profile=${MYOS_IMAGE_PROFILE:-serial}
case $profile in
  serial) output=uefi; filename=myos-uefi.qcow2;;
  desktop)
    output=${MYOS_DESKTOP_ARTIFACT_NAME:-desktop}
    [[ $output == desktop || $output =~ ^desktop-[a-z0-9][a-z0-9-]{0,31}$ ]] ||
      { printf '%s\n' 'invalid desktop output name' >&2; exit 64; }
    filename=myos-desktop.qcow2
    ;;
  *) echo 'unknown UEFI image profile' >&2; exit 64;;
esac
die() { printf 'uefi-image: %s\n' "$*" >&2; exit 1; }
preview=${MYOS_DESKTOP_PREVIEW:-0}
case $output in
  desktop-preview|desktop-preview-keys) preview_slot=1;;
  desktop-preview-online|desktop-preview-slikerachy|desktop-preview-slikerachy-audio) preview_slot=online;;
  *) preview_slot=0;;
esac
case $preview in
  0) [[ $preview_slot == 0 ]] || die 'preview slots require their explicit preview mode';;
  1|online)
    [[ $profile == desktop && $preview_slot == "$preview" &&
       ${MYOS_DESKTOP_ARCH_SNAPSHOT:-} == 2026/12/28 &&
       -z ${MYOS_DESKTOP_PASSWORD_HASH_FILE:-} &&
       ${MYOS_DESKTOP_PERSONAL:-0} == 0 ]] ||
      die 'preview requires its dedicated output, patched snapshot, and no guest credential'
    ;;
  *) die 'invalid desktop preview flag';;
esac
(( EUID != 0 )) || die 'use a project-scoped unprivileged executor'
(( $# == 1 )) || die 'usage: scripts/demo-uefi-image.sh PROJECT_SIGNED_ARCH_QCOW2'
upstream=$(realpath -e -- "$1")
[[ $upstream == "$project/out/"* && -f $upstream.sig && -f ${upstream%/*}/arch-boxes.gpg ]] || die 'missing project-local signed Arch QCOW2 inputs'
for name in out out/demo "$base"; do [[ -d $name && ! -L $name ]] || die 'build verified demo image first'; done
[[ ! -e out/demo/$output && ! -L out/demo/$output ]] || die "out/demo/$output exists; move it aside before rebuilding"
for tool in btrfs mkfs.btrfs qemu-img sfdisk python3 blkid gpgv unshare dd sha256sum; do
  command -v "$tool" >/dev/null || die "missing $tool"
done
( cd "$base"; sha256sum --strict -c SHA256SUM )
work=$(mktemp -d -- "$PWD/out/demo/uefi-image.XXXXXXXX")
export TMPDIR="$work"
mkdir -- "$work/root" "$work/artifacts" "$work/gpg"
gpgv --homedir "$work/gpg" --keyring "${upstream%/*}/arch-boxes.gpg" --status-fd 1 -- "$upstream.sig" "$upstream" > "$work/upstream.signature"
grep -Eq '^\[GNUPG:\] VALIDSIG .+ 1B9A16984A4E8CB448712D2AE0B78BF4326C6F8F$' "$work/upstream.signature" || die 'unexpected upstream signer'
qemu-img convert -f qcow2 -O raw "$upstream" "$work/source.raw"
sfdisk --json "$work/source.raw" > "$work/gpt.json"
read -r sector esp_start esp_size root_start root_size < <(python3 - "$work/gpt.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    disk = json.load(f)["partitiontable"]
def only(typecode):
    return next(p for p in disk["partitions"] if p["type"].upper() == typecode)
esp = only("C12A7328-F81F-11D2-BA4B-00A0C93EC93B")
root = only("4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709")
if disk["label"] != "gpt" or disk["sectorsize"] != 512 or esp["start"] + esp["size"] > root["start"]:
    raise SystemExit("unexpected signed upstream GPT")
print(disk["sectorsize"], esp["start"], esp["size"], root["start"], root["size"])
PY
)
[[ $sector == 512 && $esp_start =~ ^[1-9][0-9]*$ && $esp_size =~ ^[1-9][0-9]*$ && $root_start =~ ^[1-9][0-9]*$ && $root_size =~ ^[1-9][0-9]*$ ]] || die 'unexpected GPT extents'
root_uuid=$(blkid -p -O "$((root_start * sector))" -S "$((root_size * sector))" -s UUID -o value "$work/source.raw")
[[ $root_uuid =~ ^[0-9a-f-]{36}$ ]] || die 'could not read original signed Btrfs filesystem UUID'
ns() { unshare --map-auto --map-root-user --mount -- "$@"; }
cleanup_sensitive_stage() {
  local result=$?
  trap - EXIT
  # A finished image legitimately contains the guest account hash. Do not keep
  # credential-bearing copies in the intermediate tree or raw files.
  if ! ns rm -rf --one-file-system -- "$work/root" "$work/root.btrfs" "$work/disk.raw" "$work/artifacts"; then
    printf '%s\n' 'uefi-image: could not remove a credential-bearing scratch copy' >&2
    (( result != 0 )) || result=1
  fi
  exit "$result"
}
if [[ $profile == desktop && -n ${MYOS_DESKTOP_PASSWORD_HASH_FILE:-} ]]; then
  trap cleanup_sensitive_stage EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
fi
root="$work/root"
ns btrfs restore -m -S -x "$base/root.raw" "$root"
ns bash -ceu '
  root=$1; project=$2; uuid=$3
  rm -f -- "$root/etc/systemd/system/myos-demo-serial.service" \
    "$root/etc/systemd/system/multi-user.target.wants/myos-demo-serial.service" \
    "$root/etc/systemd/system/serial-getty@ttyS0.service" "$root/etc/myos-demo-bashrc"
  root_status=$(awk -F: '\''$1=="root"{print substr($2,1,1)}'\'' "$root/etc/shadow")
  [[ $root_status == "!" || $root_status == "*" ]]
  install -Dm0644 "$project/rootfs/uefi/myos-uefi-report.service" "$root/etc/systemd/system/myos-uefi-report.service"
  install -Dm0755 "$project/rootfs/uefi/uefi-report" "$root/usr/lib/myos/uefi-report"
  systemctl --root="$root" enable myos-uefi-report.service serial-getty@ttyS0.service
  systemctl --root="$root" set-default multi-user.target
  printf "UUID=%s / btrfs defaults 0 0\n" "$uuid" > "$root/etc/fstab"
  install -Dm0644 -T "$project/rootfs/overlay/etc/os-release" "$root/etc/os-release"
  cat > "$root/boot/grub/grub.cfg" <<EOF_GRUB
set timeout=1
set default=0
serial --unit=0 --speed=115200
terminal_input console serial
terminal_output console serial
menuentry "slikerachy" {
  search --no-floppy --fs-uuid --set=root $uuid
  linux /boot/vmlinuz-linux root=UUID=$uuid rootfstype=btrfs rw console=ttyS0,115200n8 systemd.show_status=1
  initrd /boot/initramfs-linux.img
}
EOF_GRUB
' _ "$root" "$project" "$root_uuid"
guest_linux_release() {
  local pkgbase
  local -a matches=()
  for pkgbase in "$root"/usr/lib/modules/*/pkgbase; do
    [[ -f $pkgbase && $(<"$pkgbase") == linux ]] || continue
    matches+=("${pkgbase%/pkgbase}")
  done
  (( ${#matches[@]} == 1 )) || return 1
  printf '%s\n' "${matches[0]##*/}"
}
if [[ $profile == desktop ]]; then
  previous_linux=$(guest_linux_release) || die 'expected exactly one signed guest Linux kernel'
  bash scripts/desktop-stage.sh "$root" "$work/artifacts/packages.txt"
  linux=$(guest_linux_release) || die 'could not identify the updated guest Linux kernel'
  [[ $linux =~ ^[A-Za-z0-9.+_-]+$ ]] || die 'invalid updated kernel release'
  if [[ $linux != "$previous_linux" ]] ||
     ! cmp -s "$root/usr/lib/modules/$linux/vmlinuz" "$root/boot/vmlinuz-linux"; then
    command -v bwrap >/dev/null || die 'bubblewrap is required to rebuild the updated guest initramfs'
    # Private PID and mount namespaces; attach only the staged root and
    # synthetic /proc, /dev, /run and /tmp. No host devices or file trees.
    ns bwrap --unshare-pid --unshare-ipc --unshare-uts --unshare-net --die-with-parent --new-session \
      --bind "$root" / --proc /proc --dev /dev --tmpfs /run --tmpfs /tmp --chdir / \
      --clearenv --setenv PATH /usr/bin --setenv HOME /root --setenv TMPDIR /tmp \
      /usr/bin/bash -ceu '
        release=$1
        install -m0644 -T "/usr/lib/modules/$release/vmlinuz" /boot/vmlinuz-linux
        mkinitcpio -S autodetect -k "$release" -g /boot/initramfs-linux.img
        test -s /boot/initramfs-linux.img
      ' _ "$linux"
  fi
  if [[ $preview != 0 ]]; then
    grep -Fxq '[initial_session]' "$root/etc/greetd/config.toml" ||
      die 'prepared guest lacks the explicit preview greetd session'
    grep -Fxq 'user = "myos-user"' "$root/etc/greetd/config.toml" ||
      die 'prepared guest preview session is not the designated non-root user'
    if [[ $output == desktop-preview-keys ]]; then
      key_witness="$project/tests/e2e/myos-preview-key-witness.py"
      key_unit="$project/tests/e2e/myos-preview-key-witness.service"
      for source in "$key_witness" "$key_unit"; do
        [[ -f $source && ! -L $source ]] || die 'missing dedicated preview key witness source'
      done
      ns install -Dm0755 -- "$key_witness" "$root/usr/local/libexec/myos-preview-key-witness"
      ns install -Dm0644 -- "$key_unit" "$root/etc/systemd/system/myos-preview-key-witness.service"
      ns systemctl --root="$root" enable myos-preview-key-witness.service
    fi
    if [[ $output == desktop-preview-slikerachy ]]; then
      brand_witness="$project/tests/e2e/myos-slikerachy-witness.py"
      brand_unit="$project/tests/e2e/myos-slikerachy-witness.service"
      for source in "$brand_witness" "$brand_unit"; do
        [[ -f $source && ! -L $source ]] || die 'missing dedicated slikerachy acceptance observer'
      done
      ns install -Dm0755 -- "$brand_witness" "$root/usr/local/libexec/myos-slikerachy-witness"
      ns install -Dm0644 -- "$brand_unit" "$root/etc/systemd/system/myos-slikerachy-witness.service"
      ns systemctl --root="$root" enable myos-slikerachy-witness.service
    fi
    if [[ $output == desktop-preview-slikerachy-audio ]]; then
      for package in pipewire pipewire-audio pipewire-alsa pipewire-pulse wireplumber; do
        grep -Eq "^$package [^[:space:]]+$" "$work/artifacts/packages.txt" ||
          die "audio preview requires the verified guest package $package"
      done
    fi
    if [[ $preview == online ]]; then
      network="$root/etc/myos/desktop/preview-network"
      [[ -f $network && ! -L $network && $(<"$network") == nat ]] ||
        die 'online preview requires the verified guest DHCP profile'
      firefox=$(awk '$1=="firefox" { count++; version=$2; if (NF!=2) bad=1 } END { if (count!=1 || bad) exit 1; print version }' "$work/artifacts/packages.txt") ||
        die 'online preview requires exactly one verified Firefox package'
      [[ $firefox =~ ^[0-9]+([.][0-9]+){1,3}-[0-9]+([.][0-9]+)?$ ]] ||
        die 'online preview Firefox version not recognized'
      rank=$(vercmp "$firefox" 162.0.2-1) || die 'could not compare Firefox patch version'
      [[ $rank == 0 || $rank == 1 ]] || die 'online preview Firefox does not meet the verified patch baseline'
      network_file="$root/usr/lib/systemd/network/20-myos-virtio.network"
      [[ -f $network_file && ! -L $network_file ]] || die 'missing signed-stage VirtIO network profile'
      ns systemctl --root="$root" enable systemd-networkd.service systemd-resolved.service
      ns ln -sfnT -- ../run/systemd/resolve/stub-resolv.conf "$root/etc/resolv.conf"
      online_witness="$project/tests/e2e/myos-preview-online-witness.py"
      online_unit="$project/tests/e2e/myos-preview-online-witness.service"
      for source in "$online_witness" "$online_unit"; do
        [[ -f $source && ! -L $source ]] || die 'missing dedicated online preview browser observer'
      done
      ns install -Dm0755 -- "$online_witness" "$root/usr/local/libexec/myos-preview-online-witness"
      ns install -Dm0644 -- "$online_unit" "$root/etc/systemd/system/myos-preview-online-witness.service"
      ns systemctl --root="$root" enable myos-preview-online-witness.service
      printf '%s\n' 'Disposable online Core OS desktop preview; non-root Hyprland session.' > "$work/artifacts/.online-preview"
    else
      printf '%s\n' 'Disposable offline Core OS desktop preview; non-root Hyprland session.' > "$work/artifacts/.offline-preview"
    fi
  fi
  if [[ ${MYOS_DESKTOP_PERSONAL:-0} == 1 ]]; then
    [[ $output != desktop-qa-* && $output != *-qa && $output != desktop-validation && -n ${MYOS_DESKTOP_PASSWORD_HASH_FILE:-} ]] ||
      die 'personal desktop requires a guest credential and a non-QA output name'
    printf '%s\n' 'Personal Core OS desktop (guest credential enrolled)' > "$work/artifacts/.personal-provisioned"
  fi
  root_size_gb=8
else
  root_size_gb=4
fi
root_sectors=$((root_size_gb * 1024 * 1024 * 1024 / sector))
truncate -s "$((root_sectors * sector))" -- "$work/root.btrfs"
ns mkfs.btrfs -q -f -L MYOSUEFI -U "$root_uuid" --rootdir "$root" "$work/root.btrfs"
truncate -s "$(((root_start + root_sectors + 2048) * sector))" -- "$work/disk.raw"
sfdisk --no-reread --no-tell-kernel --wipe never --wipe-partitions never "$work/disk.raw" <<EOF_GPT
label: gpt
unit: sectors
start=2048, size=2048, type=21686148-6449-6E6F-744E-656564454649, name="Reserved"
start=$esp_start, size=$esp_size, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI"
start=$root_start, size=$root_sectors, type=4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709, name="slikerachy"
EOF_GPT
dd if="$work/source.raw" of="$work/disk.raw" bs=4M skip="$((esp_start * sector))" seek="$((esp_start * sector))" count="$((esp_size * sector))" iflag=fullblock,skip_bytes,count_bytes oflag=seek_bytes conv=notrunc,sparse status=none
dd if="$work/root.btrfs" of="$work/disk.raw" bs=4M seek="$((root_start * sector))" iflag=fullblock oflag=seek_bytes conv=notrunc,sparse status=none
sfdisk --verify "$work/disk.raw"
qemu-img convert -f raw -O qcow2 "$work/disk.raw" "$work/artifacts/$filename"
qemu-img check -f qcow2 "$work/artifacts/$filename"
(
  cd -- "$work/artifacts"
  if [[ $profile == desktop ]]; then
    sha256sum "$filename" packages.txt arch-snapshot > SHA256SUM
    case $preview in
      1) sha256sum .offline-preview >> SHA256SUM;;
      online) sha256sum .online-preview >> SHA256SUM;;
    esac
  else
    sha256sum "$filename" > SHA256SUM
  fi
)
mv -T --no-clobber -- "$work/artifacts" "out/demo/$output"
[[ ! -e $work/artifacts ]] || die "out/demo/$output appeared during build; no files were replaced"
printf 'Built Core OS UEFI %s disk: %s/out/demo/%s/%s\n' "$profile" "$project" "$output" "$filename"
