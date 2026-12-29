#!/usr/bin/env bash
# Source from image build entry points.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
project=$(pwd -P)
die() { printf '%s: %s\n' "${0##*/}" "$*" >&2; exit 1; }
check_dir() {
  local path=$1
  [[ ! -L $path ]] && [[ ! -e $path || -d $path ]] || die "unsafe output directory: $path"
}
need() { local item; for item; do command -v "$item" >/dev/null || die "missing $item (no automatic host installation)"; done; }
namespace() { unshare --map-auto --map-root-user --mount -- "$@"; }
prepare() {
  [[ $(uname -m) == x86_64 ]] || die 'images require an x86_64 Arch-based builder'
  for location in out out/images out/work; do check_dir "$location"; done
  [[ $project =~ ^/[A-Za-z0-9_./-]+$ ]] || die 'move project to an absolute path without whitespace or special characters'
  mkdir -p -m 0700 -- out/images out/work
  work=$(mktemp -d -- "$project/out/work/${0##*/}.XXXXXXXX")
  mkdir -m 0700 -- "$work/keyring" "$work/cache"
}
pacman_config() {
  local target=$1
  snapshot=${ARCH_SNAPSHOT:-}
  [[ $snapshot =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || die 'set ARCH_SNAPSHOT=YYYY/MM/DD to choose one official Arch Linux Archive snapshot'
  [[ -f /usr/share/pacman/keyrings/archlinux.gpg ]] || die 'installed official archlinux-keyring not found'
  sed -e "s|@KEYRING@|$work/keyring|" -e "s|@CACHE@|$work/cache|" -e "s|@SNAPSHOT@|$snapshot|" \
    rootfs/build-pacman.conf > "$target"
  # Only the project keyring is initialized. It is not copied into guest images.
  namespace pacman-key --gpgdir "$work/keyring" --init
  namespace pacman-key --gpgdir "$work/keyring" --populate archlinux
  if [[ ${MYOS_REPO_DIR:-} || ${MYOS_REPO_PUBLIC_KEY:-} || ${MYOS_REPO_FINGERPRINT:-} ]]; then
    [[ -n ${MYOS_REPO_DIR:-} && -n ${MYOS_REPO_PUBLIC_KEY:-} && -n ${MYOS_REPO_FINGERPRINT:-} ]] || die 'require repo path, public key and full pinned fingerprint together'
    local repo key fingerprint
    repo=$(realpath -e -- "$MYOS_REPO_DIR")
    key=$(realpath -e -- "$MYOS_REPO_PUBLIC_KEY")
    fingerprint=${MYOS_REPO_FINGERPRINT^^}
    [[ $repo == "$project/"* && $repo =~ ^/[A-Za-z0-9_./-]+$ && $key == "$project/"* ]] || die 'repo and public key must be project-local'
    [[ $fingerprint =~ ^[0-9A-F]{40}$ || $fingerprint =~ ^[0-9A-F]{64}$ ]] || die 'invalid full fingerprint'
    [[ -f $repo/myos.db && -f $repo/myos.db.sig && -f $key ]] || die 'signed local myos database or public key missing'
    namespace pacman-key --gpgdir "$work/keyring" --add "$key"
    namespace pacman-key --gpgdir "$work/keyring" --lsign-key "$fingerprint"
    printf '\n[myos]\nSigLevel = PackageRequired DatabaseRequired\nServer = file://%s\n' "$repo" >> "$target"
    include_runtime=yes
  else
    include_runtime=no
  fi
}
package_list() {
  grep -Ev '^(#.*)?$' rootfs/packages.x86_64
  if [[ $include_runtime == yes ]]; then printf '%s\n' myos-runtime; fi
}
