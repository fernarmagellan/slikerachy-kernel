#!/usr/bin/env bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
project=$(pwd -P)
die() { printf 'demo-image: %s\n' "$*" >&2; exit 1; }
artifact_name=${MYOS_DEMO_ARTIFACT_NAME-current}
[[ $artifact_name =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$ ]] || die 'invalid demo artifact name'
case $artifact_name in uefi|uefi-persistent|desktop|desktop-persistent) die 'reserved demo artifact name';; esac
(( EUID != 0 )) || die 'run as a local unprivileged development user'
(( $# == 2 )) || die 'usage: scripts/demo-image.sh PROJECT_SIGNED_ARCH_QCOW2 PROJECT_SIGNED_MYOS_REPO'
need=(btrfs mkfs.btrfs qemu-img sfdisk python3 dd unshare pacman pacman-key gpg gpgv gpgconf sha256sum flock)
for tool in "${need[@]}"; do command -v "$tool" >/dev/null || die "missing $tool"; done
for item in out out/demo; do
  [[ ! -L $item && ( ! -e $item || -d $item ) ]] || die "unsafe directory: $item"
done
upstream=$(realpath -e -- "$1")
repo=$(realpath -e -- "$2")
[[ $upstream == "$project/out/"* && $repo == "$project/out/"* ]] || die 'all source files must reside under project out/'
[[ -f $upstream && -f $upstream.sig && -f ${upstream%/*}/arch-boxes.gpg ]] || die 'missing official Arch image, detached sig, or public keyring'
[[ -f $repo/myos-signing-key.asc && -f $repo/fingerprint ]] || die 'missing local development repo public trust'
shopt -s nullglob
packages=("$repo"/myos-runtime-*.pkg.tar.zst)
(( ${#packages[@]} == 1 )) || die 'expected one runtime package'
package=${packages[0]}
[[ -f $package && ! -L $package && -f $package.sig && ! -L $package.sig ]] || die 'missing signed runtime package'
read -r fingerprint < "$repo/fingerprint"
[[ $fingerprint =~ ^[A-F0-9]{40}$ ]] || die 'invalid local key fingerprint'
mkdir -p -- out/demo
exec 9<out/demo
flock -n 9 || die 'another demo image build is running'
artifact="out/demo/$artifact_name"
[[ ! -e $artifact && ! -L $artifact ]] || die "$artifact already exists; choose a fresh artifact name"
work=$(mktemp -d -- "$project/out/demo/build.XXXXXXXX")
export TMPDIR="$work"
mkdir -- "$work/tree" "$work/artifacts" "$work/cache" "$work/gnupg" "$work/pkg-keys"
arch_fingerprint=1B9A16984A4E8CB448712D2AE0B78BF4326C6F8F
gpgv --homedir "$work/gnupg" --keyring "${upstream%/*}/arch-boxes.gpg" --status-fd 1 -- \
  "$upstream.sig" "$upstream" > "$work/upstream.signature"
grep -Eq "^\\[GNUPG:\\] VALIDSIG .+ $arch_fingerprint$" "$work/upstream.signature" || die 'Arch signature not from pinned key'
gpg --homedir "$work/gnupg" --batch --dearmor --output "$work/pkg-key.gpg" "$repo/myos-signing-key.asc"
gpgv --homedir "$work/gnupg" --keyring "$work/pkg-key.gpg" --status-fd 1 -- \
  "$package.sig" "$package" > "$work/runtime.signature"
grep -Eq "^\\[GNUPG:\\] VALIDSIG .+ $fingerprint$" "$work/runtime.signature" || die 'runtime signature mismatch'
qemu-img convert -f qcow2 -O raw "$upstream" "$work/upstream.raw"
sfdisk --json "$work/upstream.raw" > "$work/gpt.json"
read -r unit start size < <(python3 - "$work/gpt.json" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as f:
    disk = json.load(f)["partitiontable"]
root = [p for p in disk["partitions"] if p["type"].upper() == "4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709"]
if disk["label"] != "gpt" or len(root) != 1:
    sys.exit("expected exactly one x86-64 Linux root partition")
p = root[0]
print(disk["sectorsize"], p["start"], p["size"])
PY
)
[[ $unit == 512 && $start =~ ^[1-9][0-9]*$ && $size =~ ^[1-9][0-9]*$ ]] || die 'unexpected partition table'
dd if="$work/upstream.raw" of="$work/source-root.btrfs" bs="$unit" skip="$start" count="$size" iflag=fullblock conv=sparse status=none
root="$work/tree"
ns() { unshare --map-auto --map-root-user --mount -- "$@"; }
ns btrfs restore -m -S -x "$work/source-root.btrfs" "$root"
cat > "$work/pacman.conf" <<'CONF'
[options]
Architecture = x86_64
SigLevel = Required
LocalFileSigLevel = Required
CONF
export XDG_RUNTIME_DIR="$work/gnupg"
ns pacman-key --gpgdir "$work/pkg-keys" --init
ns pacman-key --gpgdir "$work/pkg-keys" --add "$repo/myos-signing-key.asc"
ns pacman-key --gpgdir "$work/pkg-keys" --lsign-key "$fingerprint"
ns pacman -U --noconfirm --noscriptlet --config "$work/pacman.conf" --root "$root" \
  --cachedir "$work/cache" --gpgdir "$work/pkg-keys" --logfile "$work/package.log" -- "$package"
ns pacman -Q --config "$work/pacman.conf" --root "$root" glibc gcc-libs systemd dbus myos-runtime > "$work/artifacts/packages.txt"
ns gpgconf --homedir "$work/pkg-keys" --kill all || :
ns bash -ceu '
  root=$1; project=$2; artifacts=$3
  install -m 0644 -T "$project/rootfs/overlay/etc/os-release" "$root/etc/os-release"
  install -m 0644 -T "$project/rootfs/overlay/etc/hostname" "$root/etc/hostname"
  install -m 0644 -T "$project/rootfs/overlay/etc/locale.conf" "$root/etc/locale.conf"
  install -m 0644 -T "$project/rootfs/demo/myos-demo-bashrc" "$root/etc/myos-demo-bashrc"
  install -Dm0644 "$project/rootfs/demo/myos-demo-serial.service" "$root/etc/systemd/system/myos-demo-serial.service"
  install -m 0444 /dev/null "$root/etc/machine-id"
  printf "/dev/vda / btrfs defaults 0 0\n" > "$root/etc/fstab"
  systemctl --root="$root" mask serial-getty@ttyS0.service sshd.service sshd.socket \
    cloud-init-local.service cloud-init-network.service cloud-config.service cloud-final.service \
    systemd-networkd-wait-online.service systemd-time-wait-sync.service
  systemctl --root="$root" enable myosd.service myos-demo-serial.service
  install -m 0644 "$root/boot/vmlinuz-linux" "$artifacts/vmlinuz"
  install -m 0644 "$root/boot/initramfs-linux.img" "$artifacts/initramfs.img"
' _ "$root" "$project" "$work/artifacts"
truncate -s 4G -- "$work/artifacts/root.raw"
ns mkfs.btrfs -q -f -L MYOSDEMO --rootdir "$root" "$work/artifacts/root.raw"
( cd -- "$work/artifacts"; sha256sum root.raw vmlinuz initramfs.img > SHA256SUM )
mv -T --no-clobber -- "$work/artifacts" "$artifact"
[[ ! -e $work/artifacts ]] || die "$artifact was created concurrently"
printf 'Built disposable Core OS artifact: %s/%s\n' "$project" "$artifact"
