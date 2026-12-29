#!/usr/bin/env bash
iso_name=myos
iso_label=MYOS_010
iso_publisher='slikerachy'
iso_application='slikerachy live and recovery'
iso_version=0.1
install_dir=myos
arch=x86_64
bootmodes=('uefi.systemd-boot')
pacman_conf=pacman.conf
airootfs_image_type=squashfs
airootfs_image_tool_options=('-comp' 'zstd')
