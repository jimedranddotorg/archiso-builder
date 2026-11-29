# Unofficial CLI/TUI Offline Installer

A self-contained Bash installer (`scripts/cli-installer/install-system`) for **Arch Linux** and **CachyOS** live ISOs (installed at `/usr/local/bin/install-system`).

Every ISO built by `scripts/build.sh` and `scripts/build-cachyos.sh` includes both `/usr/local/bin/install-system` (offline image unpack) and official `archinstall`.

## Usage on a Live ISO

```bash
sudo install-system [--tui | --cli | --no-color | --help]
```

## Navigation & Features

- **7-Step Guided Wizard with `<Back>`**:
  1. **Welcome & Interface** (`TUI` via `whiptail`/`dialog` or clean `CLI`)
  2. **Language & Locale** (curated common UTF-8 locales + search across 100 locales)
  3. **Keyboard Layout & Console Keymap** (`vconsole.conf` + X11 `00-keyboard.conf`)
  4. **Timezone** (auto-detected + regional browser + NTP)
  5. **Disk, Filesystem & openSUSE-style Btrfs Snapper**:
     - Automatic GPT (`1 MiB bios_grub + 512 MiB ESP + 4 GiB swap + root`) or Manual (`cfdisk`)
     - Supports `ext4`, `btrfs`, `xfs`, `f2fs`
     - On `btrfs`: optional openSUSE-style subvolumes (`@`, `@home`, `@snapshots`, `@var_log`, `@var_cache` with `nodatacow`) + `snapper` + `snap-pac` + `grub-btrfs` bootable snapshots
  6. **User Account, Shell & Hostname**:
     - `wheel` sudoers (`/etc/sudoers.d/10-wheel`)
     - Login shell picker (`bash`, `zsh`, `fish`)
  7. **Review & Confirm**: Edit any previous step directly before writing to disk
- **Target Finalization**: Unpacks `airootfs.sfs` or `airootfs.erofs`, restores kernels & microcode to `/boot`, runs `genfstab -U`, runs `mkinitcpio -P`, strips live ISO config/users, and installs **GRUB** (`x86_64-efi` + `i386-pc`).
