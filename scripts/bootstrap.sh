#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
printf '%s\n' 'Bootstrap checks only. It never installs host packages or changes host settings.' \
  'Arch package candidates if needed: base-devel git rust arch-install-scripts archiso' \
  'qemu-system-x86 qemu-img edk2-ovmf mtools dosfstools e2fsprogs systemd-container'
exec bash scripts/doctor.sh "${1:-all}"
