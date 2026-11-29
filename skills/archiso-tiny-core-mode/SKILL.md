---
name: archiso-tiny-core-mode
description: Build and operate the Tiny Core-inspired ultra-minimal CLI profile (--profile=tiny) in archiso-builder using Pacman NoExtract stripping, --tiny-firmware=none|full, copytoram RAM boot, tce-load/pac-load on-demand packages, tce-ab, and filetool mydata.tgz persistence.
---

# Tiny Core-Style Arch CLI Mode (`--profile=tiny`)

Build and use ultra-compact Arch Linux and CachyOS CLI ISOs or disk images inspired by Tiny Core Linux (`scripts/lib/tiny.sh`).

## Building Locally

```bash
# Ultra-minimal ISO (~250 MB, skips linux-firmware/docs/manpages/non-English locales, xz compressed)
./scripts/build.sh --advanced --no-interactive --profile=tiny --tiny-firmware=none --comp=xz -

# Hardware-ready Tiny CLI ISO (bundles linux-firmware + microcode for Wi-Fi/bare-metal)
./scripts/build.sh --advanced --no-interactive --profile=tiny --tiny-firmware=full --comp=xz -

# Compact Tiny Removable USB image (default 8 GB, min 4 GB, compressed to .img.xz)
./scripts/build-removable.sh --advanced --no-interactive --profile=tiny --disk-size=8 -
```

## Size-Stripping Architecture (`scripts/lib/tiny.sh`)

- **Pacman `NoExtract`**: Excludes `/usr/share/man/*`, `/usr/share/info/*`, `/usr/share/groff/*`, `/usr/share/gtk-doc/*`, `/usr/share/help/*`, `/usr/share/doc/*` (retaining `copyright`), and non-English locales while preserving `en*`.
- **Initramfs & Rootfs**: `mkinitcpio` uses `COMPRESSION="xz"` (`-9e`) without PXE modules; ISO defaults to `mksquashfs -comp xz -Xbcj x86`.
- **GRUB Dual Entries**: Provides **Standard Live Mode** alongside **Tiny Core RAM Mode (`copytoram=y`)**, loading `airootfs.sfs` completely into RAM so the boot USB can be unplugged.

## Runtime Tools Inside the Booted System

- **`tce-load` (`tc-pkg` / `pac-load`)**:
  - `tce-load -wi <pkg...>`: Syncs pacman DB if empty, installs `.pkg.tar.zst` into persistent `tce/optional` (or `/var/cache/tce/optional`), records `<pkg>` in `/etc/tce/onboot.lst`, and clears `/var/lib/pacman/sync/*` in `copytoram` mode.
  - `tce-load -w <pkg...>` / `-i <pkg...>` / `-s <query>` / `-l`: Download-only, offline cache install, search, and list.
  - `tce-load --firmware`: Installs `linux-firmware` on demand for Wi-Fi/GPU hardware when built with `--tiny-firmware=none`.
  - `tce-load --clean-ram`: Clears Pacman sync DB and cache from RAM.
- **`tce-ab` (`pac-ab`)**: Interactive CLI package browser menu.
- **`filetool` (`filetool.sh`) + `avb-tiny-restore.service`**:
  - Backs up paths listed in `/opt/.filetool.lst` (excluding `/opt/.xfiletool.lst`) into `mydata.tgz` on any partition labeled `TCE`, `PERSIST`, or `writable` (`sudo filetool -b`).
  - Automatically restores `mydata.tgz` and replays cached `tce/optional/*.pkg.tar.*` packages on boot.
- **MOTD**: `/etc/profile.d/98-avb-tiny-motd.sh` prints boot mode (`RAM [copytoram]`, `Live Media`, or `Disk`), kernel, RAM usage, IPv4, and quick commands.
