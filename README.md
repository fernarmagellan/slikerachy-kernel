# slikerachy Kernel Integration

Boot and image-building source for an Arch-based x86-64 guest. **This is not a
Linux fork or a kernel distribution.** slikerachy uses the stock Arch Linux
`linux` and `linux-lts` packages. This repository contains project-owned
configuration, scripts and a small PID 1 test fixture, not kernel source,
modules, firmware, vendor bootloader binaries or compiled images.

- [System source and complete desktop builder](https://github.com/fernarmagellan/slikerachy)
- [Project documentation and verification status](https://github.com/fernarmagellan/slikerachy-docs)
- [Arch Linux packages](https://archlinux.org/packages/) and [official signed image sources](https://archlinux.org/download/)

## What is included

| Path | Purpose |
| --- | --- |
| `boot/`, `initramfs/` | systemd-boot configuration and mkinitcpio modules for a guest with VirtIO storage |
| `iso/` | Archiso profile, live initramfs configuration, and standard/LTS boot entries |
| `rootfs/` | Minimal package list, release identity and separate serial-boot profiles |
| `scripts/` | Prerequisite checks, signed-input serial image assembly, regular-file disk/live image construction, and QEMU launchers |
| `tests/e2e/early_boot.*` | A synthetic, diskless, networkless PID 1 boot check for QEMU |

The headless disk and smoke scripts are included here. The desktop builder,
runtime package source and expanded integration tests live in the system
repository. Use that repository for graphical and desktop profiles.

## What was actually verified

- **Diskless early userspace:** QEMU TCG and KVM both ran the fixture as PID 1
  and confirmed procfs and the serial console, then powered off. This test
  uses the host's readable Linux image as input, not a system release image.
- **Assembled serial demo:** a separately assembled Btrfs guest using stock
  Arch Linux reached systemd and the packaged runtime in QEMU. The opt-in
  root shell is for the isolated, disk-overlay, networkless demo only.
- **UEFI QCOW2:** QEMU/KVM and OVMF booted through GRUB into stock Arch Linux
  and systemd in the assembled filesystem. The normal-auth profile reached
  a serial login prompt with root locked and no default password.
- **Not established:** a working Archiso release, Linux LTS boot, Secure Boot,
  physical-machine support, or bit-for-bit reproducible release images.

## Re-run the checks

Use an Arch-derived x86-64 build environment. Start with the read-only
prerequisite checks; scripts do not install host packages. KVM requires
access to `/dev/kvm`. Use TCG when KVM is unavailable.

```sh
bash scripts/doctor.sh vm
bash scripts/doctor.sh images
bash tests/e2e/early_boot.sh --tcg
# Optional, with KVM access:
bash tests/e2e/early_boot.sh --kvm
```

To reproduce the serial paths, prepare a versioned official Arch QCOW2,
its detached signature and the trusted Arch-boxes verification keyring
as project-local inputs in `out/`. At the corresponding revision of the
system repository, build a signed development runtime repository
(`make release packages repo`); transfer only the signed runtime package,
signature, exported public key and pinned fingerprint into this checkout's
`out/`. Keep signing secrets out of the checkout and guest. Set the shell
variables below to those actual project-local inputs:

```sh
bash scripts/demo-image.sh "$ARCH_DEMO_IMAGE" "$MYOS_REPO_DIR"
bash scripts/demo-boot.sh --kvm

# Normal authentication, no direct kernel bypass:
MYOS_IMAGE_PROFILE=serial bash scripts/demo-uefi-image.sh "$ARCH_DEMO_IMAGE"
bash scripts/demo-uefi-boot.sh --kvm
```

The launchers use disposable disk overlays by default; the serial demo has
no NIC, host shares, physical-disk mapping or port forwarding. The UEFI
command needs OVMF firmware and uses project-local guest data. The
archive-based `rootfs.sh` / `disk.sh` / `iso.sh` paths need additional
tools (including pacstrap, mtools, or Archiso as applicable), a supported
private build environment, and a pinned `ARCH_SNAPSHOT=YYYY/MM/DD` for the
rootfs/ISO steps. Listing these paths does not certify their output.

## Provenance and licensing

`SOURCE-MANIFEST.tsv` lists the exact source commit and Git blob ID of each
exported project source file; the README and manifest are local repository
documentation. No license grant is declared for the project-owned files in
this repository. Upstream Linux, Arch packages and boot software retain
their respective licenses and are not redistributed here.
