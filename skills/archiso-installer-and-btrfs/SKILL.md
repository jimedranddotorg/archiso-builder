---
name: archiso-installer-and-btrfs
description: Operate, customize, and validate the offline 7-step installer (scripts/cli-installer/install-system), Arch Calamares configuration (scripts/calamares/), openSUSE-style Btrfs subvolumes with Snapper + grub-btrfs, strict xz (.img.xz) disk image compression, and standard archiso profile export (--export-profile / --mkarchiso).
---

# Offline Installers, openSUSE Btrfs Snapshots & Disk Exports

Manage target installation flows, Btrfs snapshot layouts, compressed `.img.xz` outputs, and repository validation checks.

## Target Installers on Live ISOs

1. **`/usr/local/bin/install-system` (`scripts/cli-installer/install-system`)**:
   - Ships on every ISO (with desktop shortcut on graphical sessions).
   - 7-step guided `whiptail`/`dialog` TUI or plain CLI wizard with `<Back>` at every step and Summary step-jump editing (Steps 2–6):
     - Detects `/run/archiso/bootmnt/arch/x86_64/airootfs.sfs` (`squashfs`) or `airootfs.erofs` (`erofs`).
     - Supports Automatic GPT (`1 MiB bios_grub + 512 MiB ESP + 4 GiB swap + root`) or Manual (`cfdisk`).
     - Supports `ext4`, `btrfs`, `xfs`, `f2fs` + **openSUSE-style Btrfs subvolumes & Snapper** toggle.
     - Lets the user choose login shell (`bash`, `zsh`, `fish`), configures `wheel` sudoers (`/etc/sudoers.d/10-wheel`), `genfstab -U`, `locale-gen`, `vconsole.conf`, `mkinitcpio -P`, and **GRUB** (`x86_64-efi` + `i386-pc`).
2. **Official `archinstall`**: Pre-installed from `[extra]` on all ISOs.
3. **Calamares**:
   - **Vanilla Arch (`scripts/calamares/`)**: Custom Arch config using `cachyos-calamares-qt6-grub` (`backend: pacman`, `initcpiocfg` + `initcpio`, `wheel` group, openSUSE `btrfsSubvolumes`, `grubcfg`, `bootloader`, `shellprocess@prepare-target-boot`, `shellprocess@remove-live-installer`).
   - **CachyOS (`build-cachyos*.sh`)**: Uses CachyOS's official packaged configuration shipped directly by `cachyos-calamares` / `cachyos-calamares-deckify` without overwriting `/etc/calamares/modules/*`.

## openSUSE-Style Btrfs Layout & Snapper

When Btrfs subvolumes + Snapper are enabled (in `install-system` or `build-vm.sh` / `build-removable.sh --root-fs=btrfs`):
- Subvolumes: `@` (`/`), `@home` (`/home`), `@snapshots` (`/.snapshots`), `@var_log` (`/var/log`, `nodatacow` via `chattr +C`), and `@var_cache` (`/var/cache`, `nodatacow`).
- Mount options: `compress=zstd:1,noatime` on `@`, `@home`, `@snapshots`.
- Packages & services: `btrfs-progs`, `snapper`, `snap-pac` (automatic pre/post `pacman` snapshots), `grub-btrfs`, `inotify-tools`, `grub-btrfsd.service`, plus `grub-btrfs-overlayfs` in `mkinitcpio.conf` `HOOKS`.

## Strict `.img.xz` Compression & `archiso` Profile Export

- **Non-ISO disk images** (`vm` and `removable`): Raw `.img` and exported VM formats (`.qcow2`, `.vdi`, `.vmdk`, `.vhdx`) are compressed with `xz -9e -T0` to `.img.xz` and `.<fmt>.xz`, each paired with `.sha1` and `.sha256` checksums. Decompress before flashing or attaching:
  ```bash
  xz -d <artifact>.img.xz
  # or flash removable USB directly:
  xzcat <artifact>.img.xz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
  ```
- **Standard Archiso Profile Export**: Pass `--export-profile=/path/to/profile` (or `--mkarchiso` to build with `mkarchiso` directly) to emit a complete Arch Wiki profile (`profiledef.sh`, `packages.x86_64`, `pacman.conf`, `grub/`, `airootfs/`).

## Sync & Validation Rules After Editing

1. Keep `SUPPORTED_LOCALES` in `scripts/cli-installer/install-system` identical to `scripts/calamares/i18n/SUPPORTED`.
2. Keep every config key in `scripts/build.cfg.example` present in the `case "$key"` allowlist in `scripts/lib/common.sh`.
3. Run syntax and static analysis checks after any edit:
   ```bash
   bash -n start-here.sh scripts/*.sh scripts/lib/*.sh scripts/cli-installer/install-system scripts/arch-apparmor-migrate
   shellcheck -x -P scripts start-here.sh scripts/build*.sh scripts/cli-installer/install-system scripts/arch-apparmor-migrate
   shellcheck -s bash -e SC2034 -x -P scripts/lib scripts/lib/*.sh
   ```
