# Build Scripts Reference

The six entrypoints in `scripts/` source shared modules under `scripts/lib/`:

- `scripts/lib/ui.sh`: semantic CLI logging (`NO_COLOR` / `TERM=dumb` safe), Arch Blue / CachyOS Teal `whiptail`/`dialog` TUI themes, storage estimation, read-only `free-my-arch` hygiene tips, and GNU `screen` launcher.
- `scripts/lib/common.sh`: CLI/config parsing, clean `pacman.conf` generator, `pacstrap_base`, `arch-chroot` runner, kernel/DE/WM/DM stacks, `paru` AUR builder, Gaming/SteamOS stack, browsers (`firefox` + `helium-browser-bin`), hooks, and `--export-profile`.
- `scripts/lib/cachyos.sh`: `[cachyos]` keyring/mirrorlist setup, `cachyos-settings`, `ananicy-cpp`, `scx-scheds`, per-DE settings, and Deckify handheld packages.
- `scripts/lib/tiny.sh`: Tiny Core-inspired `--profile=tiny` (Pacman `NoExtract`, `--tiny-firmware`, `tce-load`/`pac-load`, `tce-ab`/`pac-ab`, `filetool`, `avb-tiny-restore.service`, Tiny Core MOTD).
- `scripts/lib/iso.sh`: `mkinitcpio-archiso` live initramfs, GRUB UEFI+BIOS hybrid ISO (`zstd`/`xz`/`erofs`), Calamares + `install-system` + `archinstall`, `memtest86+`, `edk2-shell`, and `xorriso`.
- `scripts/lib/disk-image.sh`: `vm` and `removable` GPT `.img` builder with optional openSUSE-style Btrfs subvolumes + Snapper, `genfstab -U`, `mkinitcpio -P`, GRUB, and strict `xz -9e -T0` compression (`.img.xz` + `.qcow2.xz`/`.vdi.xz`/`.vmdk.xz`/`.vhdx.xz`).

## Entrypoints

| Script | Distro | Mode | Default Config | Workspace Subdir |
| --- | --- | --- | --- | --- |
| `build.sh` | Vanilla Arch | ISO | `build.cfg` | `workspace` |
| `build-vm.sh` | Vanilla Arch | VM `.img.xz` | `build-vm.cfg` | `workspace-vm` |
| `build-removable.sh` | Vanilla Arch | Removable `.img.xz` | `build-removable.cfg` | `workspace-removable` |
| `build-cachyos.sh` | CachyOS | ISO | `build-cachyos.cfg` | `workspace-cachyos` |
| `build-cachyos-vm.sh` | CachyOS | VM `.img.xz` | `build-cachyos-vm.cfg` | `workspace-cachyos-vm` |
| `build-cachyos-removable.sh` | CachyOS | Removable `.img.xz` | `build-cachyos-removable.cfg` | `workspace-cachyos-removable` |

## Stage Execution Syntax

```bash
./build.sh [options] [start_cmd] [-] [end_cmd]
```

Host stages (`HOST_CMD`):
- ISO builders: `setup_host`, `pacstrap_base`, `run_chroot`, `build_iso`
- Disk image builders: `setup_host`, `pacstrap_base`, `run_chroot`, `build_disk_image`

Chroot sub-stages (`CHROOT_CMD`, invoked automatically via `--chroot-internal`):
- ISO builders: `chroot_prepare`, `install_pkg`, `build_image`, `finish_up`
- Disk image builders: `chroot_prepare`, `install_pkg`, `finish_up`

## Helpers Installed on Built Systems

- `scripts/cli-installer/install-system` -> `/usr/local/bin/install-system` (on every ISO)
- `scripts/arch-apparmor-migrate` -> `/usr/local/bin/arch-apparmor-migrate` (`--enable`, `--disable`, `--status`)
