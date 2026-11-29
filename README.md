# Archiso Builder — Vanilla Arch Linux & CachyOS ISO & Image Builder

[![skills.sh](https://skills.sh/b/jimedranddotorg/archiso-builder)](https://skills.sh/jimedranddotorg/archiso-builder)

Build bootable **Vanilla Arch Linux** and **CachyOS** live ISOs (`x86_64` GRUB BIOS+UEFI hybrid), compressed VM disk images (`.img.xz` + `.qcow2.xz`, `.vdi.xz`, `.vmdk.xz`, `.vhdx.xz`), and compressed removable USB/SD disk images (`.img.xz`) using a clean `pacstrap` + `arch-chroot` + `mkinitcpio-archiso` pipeline — with optional standard `archiso` profile export (`--export-profile` / `--mkarchiso`).

> [!NOTE]
> This project is part of jimedrand.org, maintained by [jimed-rand](https://github.com/jimed-rand) and contributors.

---

## Output Targets

Six builder scripts under `scripts/` share common modules in `scripts/lib/`. Launch any script directly or run `./start-here.sh`:

| Output | Vanilla Arch | CachyOS | Notes |
| --- | --- | --- | --- |
| Live ISO | `scripts/build.sh` | `scripts/build-cachyos.sh` | Hybrid BIOS+UEFI GRUB; `zstd`/`xz`/`erofs` rootfs; includes Calamares, `install-system`, and `archinstall` |
| VM Disk Image | `scripts/build-vm.sh` | `scripts/build-cachyos-vm.sh` | Raw `.img.xz` + `.qcow2.xz`, `.vdi.xz`, `.vmdk.xz`, `.vhdx.xz` (`xz -9e -T0`) |
| Removable `.img.xz` | `scripts/build-removable.sh` | `scripts/build-cachyos-removable.sh` | Ready to flash onto USB/SD/CF media; auto-expands rootfs on first boot |

Every artifact is written with `.sha1` and `.sha256` checksum files in `~` (override with `AVB_OUTPUT_DIR`).

---

## Repositories & Host Isolation

- **Vanilla Arch (`build*.sh`)**: Always generates an isolated `pacman.conf` with `[core]`, `[extra]`, and `[multilib]` first, so host-specific repos (like CachyOS) never leak into Vanilla Arch base packages.
  - Selectable CachyOS kernels, `helium-browser-bin`, `cachyos-calamares-qt6-grub`, or Gaming extras append `[cachyos]` **below** `[core]`/`[extra]`/`[multilib]` so OS identity and base packages remain pure Vanilla Arch.
  - `--vmware-workstation` (`--obs-jim-repo`) enables `[home_jimed-rand_archlinux_Arch]` for `vmware-workstation-jim`.
- **CachyOS (`build-cachyos*.sh`)**: Places `[cachyos]` above `[core]`/`[extra]`/`[multilib]`, installs `cachyos-keyring`, `cachyos-settings`, `ananicy-cpp` + `cachyos-ananicy-rules`, `scx-scheds`, and per-desktop `cachyos-*-settings`.

---

## Profiles (`--profile=desktop|gaming|cli|tiny`)

### 1. `desktop` (Default)
- **Beginner Mode**: Clean menu of popular environments (`kde-plasma` [default], `gnome`, `cosmic`, `xfce`, `cinnamon`, `budgie`, `mate`, `lxqt`, `lxde`, `hyprland`, `sway`, `niri`, `i3`, `openbox`) with automatic Display Manager selection.
- **Advanced Mode (`--advanced`)**: Categorized menus covering:
  - **Official Arch DEs**: `kde-plasma` (`minimal`/`standard`/`full`), `gnome`, `gnome-flashback`, `cosmic`, `xfce`, `cinnamon`, `budgie`, `mate`, `lxqt`, `lxde`, `deepin`, `pantheon`, `enlightenment`, `ukui`, `phosh`, `sugar`
  - **Official Wayland Compositors & X11 WMs**: `hyprland`, `sway`, `niri`, `river`, `wayfire`, `labwc`, `weston`, `cage`, `mangowm`, `i3`, `bspwm`, `awesome`, `qtile`, `openbox`, `fluxbox`, `icewm`, `jwm`, `windowmaker`, `fvwm3`, `herbstluftwm`, `xmonad`
  - **Unofficial AUR DEs & WMs (via `paru`)**: `cutefish`, `lumina`, `cde`, `sonicde`, `paperde`, `thedesk`, `orbitiny`, `swayfx`, `dwl`, `dwm`, `miracle-wm`, `pinnacle-comp`, `leftwm`, `spectrwm`, `berry`, `cwm`, `afterstep`, `windowlab`
  - **Custom Package List (`--desktop=custom --custom-desktop="..."`)** and **Display Manager override** (`--display-manager=sddm|gdm|lightdm|cosmic-greeter|plasma-login-manager|greetd|ly|lemurs|emptty|lxdm|none`).
- **Default Browsers**: Both **Firefox** and **Helium (`helium-browser-bin`)** pre-installed by default (`--no-firefox`, `--no-helium` to skip), plus optional Brave, LibreWolf, Chromium, Vivaldi, and Thunderbird.
- **AUR Helper**: `paru` pre-installed by default (`--no-paru` to skip).
- **GPU Drivers**: Open-source Mesa (AMD RADV + Intel ANV + Nouveau NVK + 32-bit Vulkan) by default, plus `--nvidia=none|open|proprietary|legacy`.

### 2. `gaming` (SteamOS / Deck Mode)
- Auto-boots directly into **Gamescope + Steam Big Picture (Deck UI)** with a **Switch to Desktop Mode** helper (`steamos-switch-to-desktop`) and **Return to Gaming Mode** launcher.
- Includes `steam`, `gamescope`, `gamemode`, `mangohud`, `goverlay`, `lutris`, `umu-launcher`, `wine-staging`, `winetricks`, `scx-scheds` (`scx_lavd`), Arch Wiki Gaming `sysctl` (`vm.max_map_count = 2147483642`, `kernel.split_lock_mitigate = 0`), NTSYNC udev rules, and CachyOS Deckify / `protonup-qt` / `heroic-games-launcher-bin` / `hhd` extras (mirrored cleanly on both Vanilla Arch and CachyOS).

### 3. `cli`
- Full console environment with `zsh` + `grml-zsh-config` (official Arch ISO shell), `paru`, `zram-generator`, `iwd` + `systemd-networkd` (or `NetworkManager`), `btrfs-progs`, `snapper`, `snap-pac`, `grub-btrfs`, `archinstall`, and `/usr/local/bin/install-system`.

### 4. `tiny` (Tiny Core-Style CLI — `scripts/lib/tiny.sh`)
- **Pacman `NoExtract` Stripping**: Excludes `/usr/share/man/*`, `/usr/share/info/*`, `/usr/share/doc/*` (retaining licenses), and non-English locales.
- **Selectable Firmware (`--tiny-firmware=none|full`, default `none`)**: Ultra-small ~250 MB base ISO when `none`; install firmware anytime on-demand via `tce-load --firmware`.
- **Dual GRUB Modes**: Standard Live Mode + **Tiny Core RAM Mode (`copytoram=y`)**.
- **Tiny Core Utilities (Pacman Edition)**:
  - `tce-load` (`tc-pkg`, `pac-load`) & `tce-ab` (`pac-ab`): On-demand package loader (`-wi`, `-w`, `-i`, `-s`, `-l`, `--firmware`, `--clean-ram`).
  - `filetool` (`filetool.sh`) + `avb-tiny-restore.service`: Persistent `mydata.tgz` backup/restore to a partition labeled `TCE`, `PERSIST`, or `writable`.
  - Tiny Core-style status MOTD (`/etc/profile.d/98-avb-tiny-motd.sh`).

---

## Live Installers (`install-system` + `archinstall` + Calamares)

Every ISO includes:
1. **`/usr/local/bin/install-system`** (Unofficial 7-Step TUI/CLI Offline Installer):
   - `<Back>` button at every step, Summary step-jump editing, curated common locales + search, regional timezones, Automatic GPT or `cfdisk` manual partitioning, **openSUSE-style Btrfs subvolumes (`@`, `@home`, `@snapshots`, `@var_log`, `@var_cache`) + Snapper + `snap-pac` + `grub-btrfs`**, login shell picker (`bash`/`zsh`/`fish`), `genfstab -U`, `mkinitcpio -P`, and **GRUB** (`x86_64-efi` + `i386-pc`).
2. **`archinstall`**: Official Arch Linux guided installer.
3. **Calamares**: Graphical installer (`desktop`/`gaming` ISOs). Vanilla Arch uses the custom Arch Linux config in `scripts/calamares/` (`initcpiocfg`, `initcpio`, `wheel` group, openSUSE Btrfs subvolumes, GRUB), while CachyOS builds keep CachyOS's official packaged Calamares configuration directly from `cachyos-calamares` / `cachyos-calamares-deckify`.

---

## Quick Start

```bash
# Interactive launcher
./start-here.sh

# Vanilla Arch KDE Plasma ISO (fast zstd compression)
./scripts/build.sh --profile=desktop --desktop=kde-plasma --kernel=linux -

# Vanilla Arch SteamOS-style Gaming ISO with CachyOS kernel
./scripts/build.sh --profile=gaming --kernel=cachyos -

# CachyOS Desktop VM image (.img.xz + .qcow2.xz) with Btrfs + Snapper
./scripts/build-cachyos-vm.sh --profile=desktop --root-fs=btrfs --formats=qcow2 -

# Tiny Core-style Arch CLI ISO (ultra-small, RAM copytoram + tce-load)
./scripts/build.sh --profile=tiny --tiny-firmware=none --comp=xz -

# Export a standard Arch Wiki archiso profile alongside building
./scripts/build.sh --advanced --export-profile=/tmp/my-archlive -
```

---

## Verification & Testing in QEMU

```bash
sha256sum -c <artifact>.sha256
qemu-system-x86_64 -cdrom <archlinux.iso> -m 4096 -enable-kvm
```

---

## Agent Skills for Local Machine Builds (`skills.sh`)

This repository ships 4 modular agent skills under `skills/` so coding agents (Claude Code, OpenCode, Codex, Cursor, Gemini CLI, etc.) can run and troubleshoot local builds directly on your machine (not via GitHub Actions):

| Skill | Purpose |
| --- | --- |
| [`archiso-live-builder`](./skills/archiso-live-builder/SKILL.md) | Root orchestrator for local host preflight, disk space checks, interactive/`--advanced` builds, GNU `screen` queues, and QEMU verification. |
| [`archiso-desktop-gaming-customizer`](./skills/archiso-desktop-gaming-customizer/SKILL.md) | Configures DEs, Wayland/X11 WMs, Display Managers, GPU drivers, Gaming/SteamOS Deck Mode, AUR (`paru`), browsers, and build hooks. |
| [`archiso-tiny-core-mode`](./skills/archiso-tiny-core-mode/SKILL.md) | Builds and operates the Tiny Core-inspired `--profile=tiny` edition (`tce-load`, `tce-ab`, `filetool`, `copytoram=y`). |
| [`archiso-installer-and-btrfs`](./skills/archiso-installer-and-btrfs/SKILL.md) | Configures `install-system`, Arch `scripts/calamares/`, openSUSE-style Btrfs + Snapper, `.img.xz` exports, and `--export-profile`. |

Install all skills via `skills.sh`:
```bash
npx skills add jimedranddotorg/archiso-builder -g
```

---

## License

Licensed under **GNU General Public License v2.0**. See `LICENSE`.
