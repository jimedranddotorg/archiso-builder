---
name: archiso-live-builder
description: Build, customize, resume, and verify Vanilla Arch Linux and CachyOS Live ISOs, compressed VM images (.img.xz), and removable USB images (.img.xz) locally on a user's machine (native Arch/CachyOS or Docker on macOS/non-Arch Linux) using ~/Git/archiso-builder (start-here.sh and scripts/build*.sh). Use whenever the user wants to build an ISO or disk image locally—never route local user builds through GitHub Actions.
---

# Arch Linux & CachyOS Local Builder (`archiso-builder`)

Drive **local-machine builds** of Vanilla Arch Linux and CachyOS Live ISOs, VM disk images (`.img.xz` + `.qcow2.xz`/`.vdi.xz`/`.vmdk.xz`/`.vhdx.xz`), and removable USB images (`.img.xz`) directly from this repository. Execute builds locally on the host (or inside Docker via `start-here.sh` on macOS/non-Arch hosts), never via GitHub Actions.

## Sibling Specialist Skills

Load the matching companion skill when a request enters its branch:
- **Desktops, WMs, GPUs, Gaming/SteamOS, AUR, Hooks**: [`archiso-desktop-gaming-customizer`](../archiso-desktop-gaming-customizer/SKILL.md)
- **Tiny Core-style CLI (`--profile=tiny`)**: [`archiso-tiny-core-mode`](../archiso-tiny-core-mode/SKILL.md)
- **Installers (`install-system`, `calamares`), openSUSE Btrfs/Snapper, `.img.xz`, `--export-profile`**: [`archiso-installer-and-btrfs`](../archiso-installer-and-btrfs/SKILL.md)

## Local Build Execution Workflow

### 1. Host & Storage Preflight (Read-Only First)
Check host OS, free space on the workspace filesystem, and available RAM before invoking a build:

```bash
cat /etc/os-release | grep -E '^(ID|ID_LIKE|PRETTY_NAME)='
df -h / /var/cache "$HOME"
free -h
```

- **Workspace placement**: On hosts where `/tmp` is a small `tmpfs` (e.g., 4–8 GiB RAM machines), keep the workspace on disk (`/var/cache/archiso-builder` or `ARCHISO_BUILDER_WORKSPACE=~/avb-workspace`), never on `/tmp`.
- **Disk space baseline**:
  - Live ISO: `>= 12 GB` free (`desktop`/`gaming`), `>= 8 GB` (`cli`), `>= 5 GB` (`tiny`).
  - VM / Removable `.img.xz`: `>= 10 GB + disk_size_gb` (plus `6 GB` if exporting VM formats).
  - If space is tight, share `/var/cache/pacman/pkg` (default) and show read-only cleanup suggestions (`sudo paccache -rk1`, `pacman -Qtdq`, `sudo journalctl --vacuum-size=200M`)—confirm with the user before deleting any host files.
- **Host dependencies**:
  - Native Arch / CachyOS: `start-here.sh` and `setup_host` install missing tools via `pacman -S --needed` (`arch-install-scripts`, `squashfs-tools`, `erofs-utils`, `libisoburn`, `dosfstools`, `mtools`, `grub`, `parted`, `rsync`, `xz`, `qemu-img`, plus `archiso` if `--mkarchiso` is passed).
  - macOS or non-Arch Linux: run `./start-here.sh ...` so it dispatches into a privileged `archlinux:latest` Docker container automatically.

### 2. Choose Entrypoint & Flags

| Distro | Live ISO | VM Disk Image (`.img.xz`) | Removable USB (`.img.xz`) |
| --- | --- | --- | --- |
| **Vanilla Arch** | `scripts/build.sh` | `scripts/build-vm.sh` | `scripts/build-removable.sh` |
| **CachyOS** | `scripts/build-cachyos.sh` | `scripts/build-cachyos-vm.sh` | `scripts/build-cachyos-removable.sh` |

Always inspect `./scripts/<builder>.sh --help` when checking exact flag names rather than guessing.

Common local build recipes:

```bash
# Guided interactive launcher (CLI or --ui=tui)
./start-here.sh

# Unattended Vanilla Arch KDE Plasma ISO (fast zstd compression, Firefox + Helium + paru)
./scripts/build.sh --advanced --no-interactive --profile=desktop --desktop=kde-plasma --kernel=linux --comp=zstd -

# Vanilla Arch SteamOS/Deck Gaming ISO with CachyOS kernel (keeps Vanilla Arch OS identity)
./scripts/build.sh --advanced --no-interactive --profile=gaming --kernel=cachyos -

# CachyOS Desktop VM image (.img.xz + .qcow2.xz) with openSUSE-style Btrfs + Snapper
./scripts/build-cachyos-vm.sh --advanced --no-interactive --profile=desktop --root-fs=btrfs --formats=qcow2 -

# Tiny Core-style Arch CLI ISO (ultra-compact, copytoram + tce-load + filetool)
./scripts/build.sh --advanced --no-interactive --profile=tiny --tiny-firmware=none --comp=xz -
```

### 3. Long Builds, GNU `screen` & Resuming Failed Runs
- Use `--screen` (or `./start-here.sh --multi-build` when `>= 2x` disk space is free) to run long builds in detached GNU `screen` sessions logging to `~/avb-logs/`.
- Use `--advanced` (or save settings via `--generate-config` to `scripts/build*.cfg`) to preserve `$WORKSPACE_DIR` on failure and resume from an exact stage:
  ```bash
  # Stage order: setup_host -> pacstrap_base -> run_chroot -> build_iso (or build_disk_image)
  ./scripts/build.sh --advanced --config=scripts/build.cfg run_chroot - build_iso
  ```
- Override artifact output directory with `AVB_OUTPUT_DIR=/path/to/out` (defaults to `~`).

### 4. Local Verification (Completion Criteria)
Every build is verified locally before declaring completion:

```bash
# 1. Verify artifact checksums
sha256sum -c <artifact>.sha256

# 2. Boot-test ISO in QEMU (UEFI via OVMF if available, or BIOS)
qemu-system-x86_64 -cdrom <output>.iso -m 4096 -enable-kvm

# 3. Verify compressed disk image integrity before flashing/attaching
xz -t <output>.img.xz
```
