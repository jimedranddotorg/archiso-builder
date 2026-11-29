---
name: archiso-desktop-gaming-customizer
description: Customize desktop environments, Wayland compositors, X11 window managers, Display Managers, GPU drivers (--nvidia=), Gaming/SteamOS Deck Mode (--profile=gaming), AUR packages via paru, Firefox + Helium defaults, VMware Workstation (OBS repo), AppArmor (--security=apparmor), and build hooks when building Arch Linux or CachyOS images locally.
---

# Desktop, WM, GPU, Gaming/SteamOS & Hook Customizer

Configure graphical stacks, gaming/SteamOS editions, AUR/OBS repositories, and modloader hooks for local builds in `archiso-builder`.

Consult [the full desktop, WM, kernel, and flag catalog](./references/desktop-and-wm-catalog.md) when picking non-default slugs, AUR DEs/WMs, or Display Manager overrides.

## Repository Isolation Rules

- **Vanilla Arch (`build.sh`, `build-vm.sh`, `build-removable.sh`)**: Generates a clean `pacman.conf` with `[core]`, `[extra]`, and `[multilib]` at top priority regardless of what repos exist on the host. When optional CachyOS packages are needed (CachyOS kernel, `helium-browser-bin`, `cachyos-calamares-qt6-grub`, `paru`, or Gaming Deckify extras), `[cachyos]` is appended **below** `[multilib]` so base packages and OS identity stay strictly Vanilla Arch.
- **CachyOS (`build-cachyos*.sh`)**: Places `[cachyos]` **above** `[core]`/`[extra]`/`[multilib]`, imports key `F3B607488DB35A47`, and applies `cachyos-settings`, `ananicy-cpp`, `cachyos-ananicy-rules`, `scx-scheds`, and per-desktop `cachyos-*-settings`.
- **OBS Repo (`--vmware-workstation` / `--obs-jim-repo`)**: Appends `[home_jimed-rand_archlinux_Arch]` to install `vmware-workstation-jim`.

## Desktop, WM & Display Manager Selection

- **Basic mode**: Flat menu of popular environments (`kde-plasma`, `gnome`, `cosmic`, `xfce`, `cinnamon`, `budgie`, `mate`, `lxqt`, `lxde`, `hyprland`, `sway`, `niri`, `i3`, `openbox`) with automatic best-fit Display Manager.
- **Advanced mode (`--advanced`)**: Categorized picker across Official Arch DEs, Official Wayland Compositors & X11 WMs, Unofficial AUR DEs & WMs (built via `paru`), `--desktop=custom --custom-desktop="pkg1 pkg2"`, and explicit `--display-manager=` overrides.

## Gaming / SteamOS Deck Mode (`--profile=gaming`)

Mirrored across both **Vanilla Arch** and **CachyOS**:
- **Boot & Session**: Live ISO / system auto-boots into **Gamescope + Steam Big Picture** (`gamescope-session`), with `steamos-switch-to-desktop` and `Return to Gaming Mode` launchers to switch to the chosen desktop (default `kde-plasma`).
- **Stack**: `steam`, `gamescope`, `gamemode` + `lib32-gamemode`, `mangohud` + `lib32-mangohud` + `goverlay`, `lutris`, `umu-launcher`, `wine-staging`, `winetricks`, `scx-scheds` (`scx_lavd`), `protonup-qt`, `heroic-games-launcher-bin`, `hhd`, and CachyOS Deckify packages (`linux-cachyos-deckify` / `cachyos-handheld` on CachyOS builds).
- **Kernel & Runtime Tuning**: Writes `/etc/sysctl.d/80-gamecompatibility.conf` (`vm.max_map_count = 2147483642`, `kernel.split_lock_mitigate = 0`, `vm.swappiness = 10`), `/etc/udev/rules.d/99-ntsync.rules`, and `/etc/security/limits.d/99-gaming-realtime.conf`.

## Browsers, GPU Drivers & Security

- **Browsers**: Both **Firefox** (`firefox`) and **Helium** (`helium-browser-bin`) are pre-installed by default (`--no-firefox` / `--no-helium` to disable). Optional: `--brave=none|release|origin`, `--librewolf`, `--chromium`, `--vivaldi`, `--thunderbird`.
- **GPU Drivers**: Mesa (AMD RADV + Intel ANV + Nouveau NVK + `lib32-*` Vulkan) is always installed on graphical builds. Add NVIDIA with `--nvidia=open|proprietary|legacy`.
- **Security LSM**: `--security=none` (default) or `--security=apparmor`. Every build installs `/usr/local/bin/arch-apparmor-migrate` (`--enable`, `--disable`, `--status`).

## Custom Build Hooks (`scripts/hooks/`)

Place executable (`chmod +x`) `*.sh` scripts in:
- `scripts/hooks/pre-chroot/`: runs on the host right after `pacstrap_base` (receives `$WORKSPACE_CHROOT` and all `TARGET_*` vars).
- `scripts/hooks/chroot/`: runs inside `arch-chroot` after `customize_image` (can install extra `pacman` packages or drop files into `/etc/skel/` or `/root/`).
Pass `--hooks-dir=PATH` to use a project-specific hooks folder without editing the repo tree.
