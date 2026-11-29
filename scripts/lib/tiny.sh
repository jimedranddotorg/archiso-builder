#!/bin/bash
# Tiny Core-inspired CLI profile (--profile=tiny) for Arch Linux & CachyOS:
# - Pacman NoExtract stripping (no manpages/info/docs/non-English locales)
# - Selectable build-time firmware (--tiny-firmware=none|full, default none;
#   on-demand install via 'tce-load --firmware')
# - On-demand package loader (/usr/local/bin/tce-load, tc-pkg, pac-load)
#   and interactive App Browser (/usr/local/bin/tce-ab, pac-ab)
# - Persistence backup/restore utility (/usr/local/bin/filetool & filetool.sh)
# - Auto-restore systemd unit (avb-tiny-restore.service)
# - Tiny Core-style status MOTD banner (/etc/profile.d/98-avb-tiny-motd.sh)

function is_tiny_profile() {
    [[ "${TARGET_IMAGE_PROFILE:-desktop}" == "tiny" ]]
}

function is_cli_like_profile() {
    [[ "${TARGET_IMAGE_PROFILE:-desktop}" == "cli" || "${TARGET_IMAGE_PROFILE:-desktop}" == "tiny" ]]
}

function is_gaming_profile() {
    [[ "${TARGET_IMAGE_PROFILE:-desktop}" == "gaming" ]]
}

function tiny_noextract_lines() {
    cat <<'EOF'
# Managed by archiso-builder (--profile=tiny)
NoExtract = usr/share/man/* usr/share/info/* usr/share/groff/* usr/share/gtk-doc/* usr/share/help/*
NoExtract = usr/share/doc/* !usr/share/doc/*/copyright
NoExtract = usr/share/locale/* !usr/share/locale/locale.alias !usr/share/locale/en*/*
EOF
}

function configure_tiny_chroot_policies() {
    is_tiny_profile || return 0
    echo "=====> Tiny profile: configuring pacman NoExtract rules and xz initramfs compression ..."

    if [[ -f /etc/pacman.conf ]] && ! grep -q '^NoExtract = usr/share/man/\*' /etc/pacman.conf; then
        # Insert NoExtract right under [options]
        local tmp_conf
        tmp_conf="$(mktemp)"
        awk '
            /^\[options\]/ {
                print
                print "# Managed by archiso-builder (--profile=tiny)"
                print "NoExtract = usr/share/man/* usr/share/info/* usr/share/groff/* usr/share/gtk-doc/* usr/share/help/*"
                print "NoExtract = usr/share/doc/* !usr/share/doc/*/copyright"
                print "NoExtract = usr/share/locale/* !usr/share/locale/locale.alias !usr/share/locale/en*/*"
                next
            }
            { print }
        ' /etc/pacman.conf > "$tmp_conf"
        mv "$tmp_conf" /etc/pacman.conf
    fi

    install -d /etc/mkinitcpio.conf.d
    cat <<'EOF' > /etc/mkinitcpio.conf.d/99-avb-tiny-xz.conf
COMPRESSION="xz"
COMPRESSION_OPTIONS=(-9e)
EOF
}

function install_tiny_core_suite() {
    is_tiny_profile || return 0
    echo "=====> Tiny profile: installing tce-load, tce-ab, filetool, and Tiny Core MOTD ..."

    install -d /usr/local/bin /etc/tce /var/cache/tce/optional /opt /etc/profile.d /etc/systemd/system

    if [[ ! -f /etc/tce/onboot.lst ]]; then
        cat <<'EOF' > /etc/tce/onboot.lst
# Packages listed here (one per line) are re-installed on boot when cached
# .pkg.tar.* files exist in the persistent tce/optional directory.
EOF
    fi

    if [[ ! -f /opt/.filetool.lst ]]; then
        cat <<'EOF' > /opt/.filetool.lst
# Paths relative to / to persist across reboots with 'sudo filetool -b'
home
root
opt/.filetool.lst
opt/.xfiletool.lst
etc/tce
etc/hostname
etc/hosts
etc/passwd
etc/group
etc/shadow
etc/gshadow
etc/sudoers.d
etc/systemd/network
etc/NetworkManager/system-connections
etc/iwd
etc/ssh
EOF
    fi

    if [[ ! -f /opt/.xfiletool.lst ]]; then
        cat <<'EOF' > /opt/.xfiletool.lst
.cache
Trash
*.tmp
*.swp
lost+found
EOF
    fi

    # 1) /usr/local/bin/tce-load (+ tc-pkg & pac-load symlinks)
    cat <<'EOF' > /usr/local/bin/tce-load
#!/usr/bin/env bash
# tce-load — Tiny Core-inspired on-demand package loader for Arch Linux (pacman)
set -euo pipefail

ONBOOT_LIST="/etc/tce/onboot.lst"
TCE_CACHE_DIR="/var/cache/tce/optional"

find_persist_tce_dir() {
    local label dev mnt
    for label in TCE PERSIST writable; do
        dev="$(blkid -L "$label" 2>/dev/null || true)"
        if [[ -n "$dev" ]]; then
            mnt="$(findmnt -rn -S "$dev" -o TARGET 2>/dev/null || true)"
            if [[ -n "$mnt" && -d "$mnt" ]]; then
                mkdir -p "$mnt/tce/optional" 2>/dev/null || true
                echo "$mnt/tce/optional"
                return 0
            fi
        fi
    done
    mkdir -p "$TCE_CACHE_DIR" 2>/dev/null || true
    echo "$TCE_CACHE_DIR"
}

need_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        exec sudo "$0" "$@"
    fi
}

ensure_sync_db() {
    if ! find /var/lib/pacman/sync -maxdepth 1 -type f -name '*.db' 2>/dev/null | grep -q .; then
        echo "==> Syncing Pacman package databases (on-demand) ..."
        pacman -Sy --noconfirm
    fi
}

record_onboot() {
    local pkg="$1"
    install -d /etc/tce
    touch "$ONBOOT_LIST"
    if ! grep -qxF "$pkg" "$ONBOOT_LIST" 2>/dev/null; then
        echo "$pkg" >> "$ONBOOT_LIST"
    fi
}

usage() {
    cat <<'HELP'
tce-load (pac-load / tc-pkg) — Tiny Core-style On-Demand Pacman Package Loader

USAGE
  tce-load -wi <pkg...>       Sync, download & install package(s) (records in onboot.lst)
  tce-load -w  <pkg...>       Download .pkg.tar.zst package(s) into tce/optional cache only
  tce-load -i  <pkg...>       Install cached .pkg.tar.zst package(s) offline from tce/optional
  tce-load -s  <query>        Search available packages in Pacman repositories
  tce-load -l                 List onboot.lst packages and cached .pkg.tar.* archives
  tce-load --firmware         Install linux-firmware for bare-metal Wi-Fi/GPU hardware
  tce-load --clean-ram        Remove /var/lib/pacman/sync & cache to reclaim RAM

ALIASES
  tce-load install <pkg...>   Same as -wi
  tce-load download <pkg...>  Same as -w
  tce-load search <query>     Same as -s
  tce-load list               Same as -l
HELP
}

if [[ $# -eq 0 ]]; then
    usage
    exit 0
fi

mode="$1"
shift

case "$mode" in
    -h|--help|help)
        usage
        ;;
    -s|search)
        [[ $# -ge 1 ]] || { echo "Usage: tce-load -s <search-term>" >&2; exit 1; }
        if ! find /var/lib/pacman/sync -maxdepth 1 -type f -name '*.db' 2>/dev/null | grep -q .; then
            need_root -s "$@"
            ensure_sync_db
        fi
        pacman -Ss -- "$*"
        ;;
    -l|list)
        cache_dir="$(find_persist_tce_dir)"
        echo "=== /etc/tce/onboot.lst ==="
        if [[ -f "$ONBOOT_LIST" ]]; then
            grep -vE '^[[:space:]]*(#|$)' "$ONBOOT_LIST" || echo "  (empty)"
        else
            echo "  (none)"
        fi
        echo
        echo "=== Cached packages (${cache_dir}) ==="
        ls -1 "$cache_dir"/*.pkg.tar.* 2>/dev/null || echo "  (no cached package archives)"
        ;;
    -w|download)
        [[ $# -ge 1 ]] || { echo "Usage: tce-load -w <pkg...>" >&2; exit 1; }
        need_root -w "$@"
        cache_dir="$(find_persist_tce_dir)"
        echo "==> Downloading $* (and dependencies) to ${cache_dir} ..."
        pacman -Syw --noconfirm --cachedir "$cache_dir" "$@"
        for p in "$@"; do
            record_onboot "$p"
        done
        echo "==> Cached in ${cache_dir} and added to ${ONBOOT_LIST}."
        ;;
    -i|load)
        [[ $# -ge 1 ]] || { echo "Usage: tce-load -i <pkg...>" >&2; exit 1; }
        need_root -i "$@"
        cache_dir="$(find_persist_tce_dir)"
        shopt -s nullglob
        pkgs=("$cache_dir"/*.pkg.tar.*)
        if (( ${#pkgs[@]} == 0 )); then
            echo "No cached package archives in ${cache_dir}. Use 'tce-load -wi $*' to fetch and install." >&2
            exit 1
        fi
        pacman -U --noconfirm --needed "${pkgs[@]}"
        ;;
    -wi|-iw|install)
        [[ $# -ge 1 ]] || { echo "Usage: tce-load -wi <pkg...>" >&2; exit 1; }
        need_root -wi "$@"
        cache_dir="$(find_persist_tce_dir)"
        pacman -Sy --noconfirm --needed --cachedir "$cache_dir" "$@"
        for p in "$@"; do
            record_onboot "$p"
        done
        if grep -qw 'copytoram' /proc/cmdline 2>/dev/null; then
            rm -rf /var/lib/pacman/sync/*
            echo "==> RAM mode (copytoram): cleared /var/lib/pacman/sync to reclaim memory."
        fi
        ;;
    --firmware)
        need_root --firmware
        cache_dir="$(find_persist_tce_dir)"
        echo "==> Installing linux-firmware (this may take a moment) ..."
        pacman -Sy --noconfirm --needed --cachedir "$cache_dir" linux-firmware
        record_onboot "linux-firmware"
        ;;
    --clean-ram)
        need_root --clean-ram
        rm -rf /var/cache/pacman/pkg/* /var/lib/pacman/sync/*
        echo "==> Cleared Pacman sync databases and cache from RAM."
        ;;
    *)
        echo "Unknown option '$mode'. Run 'tce-load --help' for usage." >&2
        exit 1
        ;;
esac
EOF
    chmod 0755 /usr/local/bin/tce-load
    ln -sf /usr/local/bin/tce-load /usr/local/bin/tc-pkg
    ln -sf /usr/local/bin/tce-load /usr/local/bin/pac-load

    # 2) /usr/local/bin/tce-ab (+ pac-ab symlink)
    cat <<'EOF' > /usr/local/bin/tce-ab
#!/usr/bin/env bash
# tce-ab (pac-ab) — Tiny Core-inspired interactive App Browser for Arch Linux
set -euo pipefail

while true; do
    printf '\n=== tce-ab: Tiny Arch CLI Application Browser ===\n'
    printf '  1) Search packages (tce-load -s)\n'
    printf '  2) Install package on-demand (tce-load -wi)\n'
    printf '  3) Download package to cache only (tce-load -w)\n'
    printf '  4) Inspect package details (pacman -Si)\n'
    printf '  5) List onboot.lst & cached packages (tce-load -l)\n'
    printf '  6) Install linux-firmware for Wi-Fi/GPU hardware\n'
    printf '  7) Reclaim RAM (clear Pacman sync DB & cache)\n'
    printf '  q) Quit\n'
    read -r -p "Select [1-7, q]: " choice || exit 0
    case "${choice,,}" in
        1|s)
            read -r -p "Search query: " q || continue
            if [[ -n "$q" ]]; then tce-load -s "$q" | ${PAGER:-less -R}; fi
            ;;
        2|i)
            read -r -p "Package name(s) to install: " pkgs || continue
            # shellcheck disable=SC2086
            if [[ -n "$pkgs" ]]; then tce-load -wi $pkgs; fi
            ;;
        3|w)
            read -r -p "Package name(s) to download: " pkgs || continue
            # shellcheck disable=SC2086
            if [[ -n "$pkgs" ]]; then tce-load -w $pkgs; fi
            ;;
        4|p)
            read -r -p "Package name to inspect: " pkg || continue
            if [[ -n "$pkg" ]]; then pacman -Si "$pkg" | ${PAGER:-less -R}; fi
            ;;
        5|l)
            tce-load -l
            ;;
        6|f)
            tce-load --firmware
            ;;
        7|c)
            tce-load --clean-ram
            ;;
        q|quit|exit)
            exit 0
            ;;
        *)
            echo "Invalid selection '$choice'."
            ;;
    esac
done
EOF
    chmod 0755 /usr/local/bin/tce-ab
    ln -sf /usr/local/bin/tce-ab /usr/local/bin/pac-ab

    # 3) /usr/local/bin/filetool (and symlink /usr/local/bin/filetool.sh)
    cat <<'EOF' > /usr/local/bin/filetool
#!/usr/bin/env bash
# filetool — Tiny Core-inspired persistence backup/restore tool (mydata.tgz)
set -euo pipefail

FILETOOL_LST="/opt/.filetool.lst"
XFILETOOL_LST="/opt/.xfiletool.lst"
ARCHIVE_NAME="mydata.tgz"

need_root() {
    if [[ "$(id -u)" -ne 0 ]]; then
        exec sudo "$0" "$@"
    fi
}

detect_persist_target() {
    local arg="${1:-}"
    if [[ -n "$arg" ]]; then
        if [[ -d "$arg" ]]; then
            echo "$arg"
            return 0
        elif [[ -b "$arg" ]]; then
            local mnt
            mnt="$(findmnt -rn -S "$arg" -o TARGET 2>/dev/null || true)"
            if [[ -z "$mnt" ]]; then
                mnt="/mnt/tce"
                mkdir -p "$mnt"
                mount "$arg" "$mnt"
            fi
            echo "$mnt"
            return 0
        fi
    fi

    local label dev mnt
    for label in TCE PERSIST writable; do
        dev="$(blkid -L "$label" 2>/dev/null || true)"
        if [[ -n "$dev" && -b "$dev" ]]; then
            mnt="$(findmnt -rn -S "$dev" -o TARGET 2>/dev/null || true)"
            if [[ -z "$mnt" ]]; then
                mnt="/mnt/tce"
                mkdir -p "$mnt"
                mount "$dev" "$mnt" 2>/dev/null || continue
            fi
            echo "$mnt"
            return 0
        fi
    done

    if mountpoint -q /mnt/tce 2>/dev/null; then
        echo "/mnt/tce"
        return 0
    fi
    return 1
}

collect_valid_paths() {
    [[ -f "$FILETOOL_LST" ]] || return 0
    local line clean
    while IFS= read -r line || [[ -n "$line" ]]; do
        clean="${line#"${line%%[![:space:]]*}"}"
        clean="${clean%"${clean##*[![:space:]]}"}"
        clean="${clean#/}"
        [[ -z "$clean" || "$clean" == \#* ]] && continue
        if [[ -e "/$clean" ]]; then
            echo "$clean"
        fi
    done < "$FILETOOL_LST"
}

usage() {
    cat <<'HELP'
filetool (filetool.sh) — Tiny Core-style Persistence Backup & Restore

USAGE
  sudo filetool -b [dev|dir]   Back up paths in /opt/.filetool.lst to mydata.tgz
  sudo filetool -r [dev|dir]   Restore mydata.tgz to / and replay cached tce/optional packages
  filetool -d                  Dry-run: list files & size to be backed up
  filetool -s                  Show persistence partition status & configuration

FILES
  /opt/.filetool.lst           Included paths (relative to /)
  /opt/.xfiletool.lst          Exclude patterns
HELP
}

mode="${1:--s}"
shift || true

case "$mode" in
    -h|--help|help)
        usage
        ;;
    -d|--dry-run|dry-run)
        mapfile -t paths < <(collect_valid_paths)
        if (( ${#paths[@]} == 0 )); then
            echo "No valid paths found in ${FILETOOL_LST}."
            exit 0
        fi
        echo "=== Paths to back up from / (${FILETOOL_LST}) ==="
        for p in "${paths[@]}"; do
            echo "  /$p"
        done
        echo
        du -shc "${paths[@]/#//}" 2>/dev/null | tail -n 1 | awk '{print "Estimated uncompressed size: " $1}'
        ;;
    -s|--status|status)
        echo "=== Persistence Status ==="
        echo "Include list : ${FILETOOL_LST}"
        echo "Exclude list : ${XFILETOOL_LST}"
        if target_dir="$(detect_persist_target "${1:-}" 2>/dev/null)"; then
            echo "Target mount : ${target_dir}"
            if [[ -f "${target_dir}/${ARCHIVE_NAME}" ]]; then
                ls -lh "${target_dir}/${ARCHIVE_NAME}"
            else
                echo "Archive      : ${target_dir}/${ARCHIVE_NAME} (not created yet — run 'sudo filetool -b')"
            fi
        else
            echo "Target mount : No partition labeled TCE / PERSIST / writable detected."
            echo "               Pass a device or directory explicitly: sudo filetool -b /dev/sdX1"
        fi
        ;;
    -b|--backup|backup)
        need_root -b "$@"
        target_dir="$(detect_persist_target "${1:-}" || true)"
        if [[ -z "$target_dir" ]]; then
            echo "ERROR: No persistence partition (labeled TCE, PERSIST, or writable) found." >&2
            echo "Label a partition with 'sudo e2label /dev/sdX1 TCE' or pass a path: sudo filetool -b /mnt/usb" >&2
            exit 1
        fi
        mapfile -t paths < <(collect_valid_paths)
        if (( ${#paths[@]} == 0 )); then
            echo "ERROR: No valid paths to back up in ${FILETOOL_LST}." >&2
            exit 1
        fi
        exclude_args=()
        [[ -f "$XFILETOOL_LST" ]] && exclude_args=(--exclude-from="$XFILETOOL_LST")
        archive="${target_dir%/}/${ARCHIVE_NAME}"
        [[ -f "$archive" ]] && cp -f "$archive" "${archive}.bak" 2>/dev/null || true
        echo "==> Backing up ${#paths[@]} path(s) to ${archive} ..."
        tar -C / -czf "$archive" "${exclude_args[@]}" "${paths[@]}"
        sync
        ls -lh "$archive"
        echo "==> Backup complete."
        ;;
    -r|--restore|restore)
        auto_mode=0
        if [[ "${1:-}" == "--auto" ]]; then
            auto_mode=1
            shift
        fi
        need_root -r "$@"
        target_dir="$(detect_persist_target "${1:-}" || true)"
        if [[ -z "$target_dir" ]]; then
            [[ "$auto_mode" -eq 1 ]] && exit 0
            echo "ERROR: No persistence partition found." >&2
            exit 1
        fi
        archive="${target_dir%/}/${ARCHIVE_NAME}"
        if [[ -f "$archive" ]]; then
            echo "==> Restoring ${archive} into / ..."
            tar -C / -xzf "$archive" --overwrite
            echo "==> Restore complete."
        elif [[ "$auto_mode" -eq 0 ]]; then
            echo "No ${ARCHIVE_NAME} found at ${archive}." >&2
            exit 1
        fi
        if [[ -d "${target_dir%/}/tce/optional" ]]; then
            shopt -s nullglob
            pkgs=("${target_dir%/}/tce/optional"/*.pkg.tar.*)
            if (( ${#pkgs[@]} > 0 )); then
                echo "==> Replaying ${#pkgs[@]} cached package(s) from ${target_dir%/}/tce/optional ..."
                pacman -U --noconfirm --needed "${pkgs[@]}" >/dev/null 2>&1 || true
            fi
        fi
        ;;
    *)
        echo "Unknown option '$mode'. Run 'filetool --help' for usage." >&2
        exit 1
        ;;
esac
EOF
    chmod 0755 /usr/local/bin/filetool
    ln -sf /usr/local/bin/filetool /usr/local/bin/filetool.sh

    # 4) Auto-restore systemd service on boot if a TCE / PERSIST volume is attached
    cat <<'EOF' > /etc/systemd/system/avb-tiny-restore.service
[Unit]
Description=Restore Tiny CLI persistence archive (mydata.tgz) and cached packages
After=local-fs.target
Before=systemd-user-sessions.service getty@tty1.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/filetool -r --auto
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    systemctl enable avb-tiny-restore.service >/dev/null 2>&1 || true

    # 5) Tiny Core-style status MOTD banner (/etc/profile.d/98-avb-tiny-motd.sh)
    cat <<'EOF' > /etc/profile.d/98-avb-tiny-motd.sh
# Tiny Core-inspired login status banner for --profile=tiny
if [ -t 1 ]; then
    _tc_distro="Arch Linux"
    [ -r /etc/os-release ] && _tc_distro="$(. /etc/os-release 2>/dev/null && printf '%s' "${PRETTY_NAME:-Arch Linux}")"
    _tc_kern="$(uname -r)"
    _tc_arch="$(uname -m)"
    _tc_boot="Disk"
    if grep -qw 'copytoram' /proc/cmdline 2>/dev/null; then
        _tc_boot="RAM (copytoram — Tiny Core mode)"
    elif [ -d /run/archiso/bootmnt ] || grep -qw 'archisobasedir=' /proc/cmdline 2>/dev/null; then
        _tc_boot="Live Media (archiso)"
    fi
    _tc_mem="$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {if (t>0) printf "%d / %d MiB (%d%% used)", (t-a)/1024, t/1024, ((t-a)*100)/t}' /proc/meminfo 2>/dev/null)"
    _tc_root="$(df -h / 2>/dev/null | awk 'NR==2 {printf "%s / %s (%s)", $3, $2, $5}')"
    _tc_ip="$(ip -4 -o addr show scope global 2>/dev/null | awk 'NR==1 {sub(/\/.*/,"",$4); print $4}')"

    printf '\n'
    printf '  \033[1;36m/\^\\\  %s — Tiny CLI Edition\033[0m\n' "$_tc_distro"
    printf '  \033[2m──────────────────────────────────────────────────────────────\033[0m\n'
    printf '   \033[1mBoot mode\033[0m : %s\n' "$_tc_boot"
    printf '   \033[1mKernel   \033[0m : %s (%s)\n' "$_tc_kern" "$_tc_arch"
    printf '   \033[1mMemory   \033[0m : %s\n' "${_tc_mem:-unknown}"
    printf '   \033[1mRoot FS  \033[0m : %s\n' "${_tc_root:-unknown}"
    [ -n "$_tc_ip" ] && printf '   \033[1mIPv4     \033[0m : %s\n' "$_tc_ip"
    printf '  \033[2m──────────────────────────────────────────────────────────────\033[0m\n'
    printf '   \033[1;32mtce-load -wi <pkg>\033[0m  Install app on-demand   \033[1;32mtce-ab\033[0m       App browser\n'
    printf '   \033[1;32mfiletool -b       \033[0m  Save state (mydata.tgz) \033[1;32mfiletool -s\033[0m  Backup status\n'
    if [ -d /run/archiso/bootmnt ] || grep -qw 'archisobasedir=' /proc/cmdline 2>/dev/null; then
        printf '   \033[1;36msudo install-system\033[0m (or \033[1;36marchinstall\033[0m) Install permanently to disk\n'
    fi
    printf '\n'
    unset _tc_distro _tc_kern _tc_arch _tc_boot _tc_mem _tc_root _tc_ip
fi
EOF
}

function strip_tiny_rootfs() {
    is_tiny_profile || return 0
    echo "=====> Tiny profile: stripping docs, manpages, info, locales, and Pacman sync DBs ..."

    # Remove unneeded/cached docs, manpages, info, and logs
    rm -rf \
        /usr/share/man/* \
        /usr/share/groff/* \
        /usr/share/info/* \
        /usr/share/gtk-doc/* \
        /usr/share/help/* \
        /var/cache/man/* \
        /var/lib/pacman/sync/* \
        /var/log/*.log \
        /var/log/pacman.log \
        /boot/*.bak 2>/dev/null || true

    # Strip non-English locales while preserving en* and locale.alias
    if [[ -d /usr/share/locale ]]; then
        find /usr/share/locale -mindepth 1 -maxdepth 1 -type d ! -name 'en*' -exec rm -rf {} + 2>/dev/null || true
    fi
    if [[ -d /usr/share/doc ]]; then
        find /usr/share/doc -type f ! -name 'copyright' ! -name 'LICENSE*' -delete 2>/dev/null || true
        find /usr/share/doc -type l -delete 2>/dev/null || true
        find /usr/share/doc -mindepth 1 -type d -empty -delete 2>/dev/null || true
    fi
}
