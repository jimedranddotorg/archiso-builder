#!/bin/bash
# Shared configuration, host lifecycle, pacstrap bootstrap, arch-chroot
# orchestration, clean pacman.conf management, kernels, DE/WM/DM stacks,
# gaming/SteamOS profile, browsers, AUR helper (paru), and archiso profile
# export for archiso-builder.

LIB_DIR="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=scripts/lib/tiny.sh
source "$LIB_DIR/tiny.sh"
# shellcheck source=scripts/lib/cachyos.sh
source "$LIB_DIR/cachyos.sh"

AVB_SYSTEM_WORKSPACE_PARENT="/var/cache/archiso-builder"
HOST_ABORT_CLEANUP_DONE=0
DATE="$(TZ="UTC" date +"%Y.%m.%d-%H%M%S")"
ISO_VERSION_DATE="$(TZ="UTC" date +"%Y.%m.%d")"
ISO_LABEL_DATE="$(TZ="UTC" date +"%Y%m")"
HOOKS_DIR="${HOOKS_DIR:-}"
PKG_CACHE_MOUNTED=0
SUDO_KEEPALIVE_PID=""
ARCHISO_PROFILE_EXPORT_DIR=""
RUN_MKARCHISO=0

if [[ -n "${ADVANCED_MODE+x}" ]]; then
    ADVANCED_MODE_EXPLICIT=1
else
    ADVANCED_MODE_EXPLICIT=0
fi
ADVANCED_MODE="${ADVANCED_MODE:-0}"

# ---------------------------------------------------------------------------
# Generic helpers
# ---------------------------------------------------------------------------
function assert_bool_var() {
    local name="$1" default="${2:-0}"
    local val="${!name:-$default}"
    case "$val" in
        0|1) ;;
        *)
            ui_err "${name} must be 0 or 1 (got: '${val}')."
            exit 1
            ;;
    esac
}

function cmd_find_index() {
    local cmd="$1" arr_name="$2" _help_fn="$3"
    local -n _arr="$arr_name"
    local i
    for ((i=0; i<${#_arr[*]}; i++)); do
        if [[ "${_arr[i]}" == "$cmd" ]]; then
            index=$i
            return
        fi
    done
    ui_err "Unknown stage command '${cmd}'. Supported commands: ${_arr[*]}. Run '$0 --help' for usage."
    exit 1
}

function parse_cmd_range() {
    local arr_name="$1" help_fn="$2"
    shift 2
    local -n _arr="$arr_name"

    if [[ $# == 0 ]]; then
        set -- "-"
    fi
    if [[ $# -gt 3 ]]; then
        ui_err "Too many stage arguments (got $#, expected at most 3: [start_cmd] [-] [end_cmd]). Run '$0 --help' for usage."
        exit 1
    fi

    local dash_flag=false
    start_index=0
    end_index=${#_arr[*]}
    local ii
    for ii in "$@"; do
        if [[ $ii == "-" ]]; then
            dash_flag=true
            continue
        fi
        cmd_find_index "$ii" "$arr_name" "$help_fn"
        if [[ $dash_flag == false ]]; then
            start_index=$index
        else
            end_index=$((index + 1))
        fi
    done
    if [[ $dash_flag == false ]]; then
        end_index=$((start_index + 1))
    fi
    if [[ $end_index -le $start_index ]]; then
        ui_err "Invalid stage range: '${_arr[end_index-1]}' comes before '${_arr[start_index]}'. Order is: ${_arr[*]}."
        exit 1
    fi
}

function host_priv() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

function setup_sudo_keepalive() {
    if [[ "${LAUNCHED_FROM_START_HERE:-0}" -eq 1 ]] || [[ "$(id -u)" -eq 0 ]]; then
        return 0
    fi
    ui_info "Requesting sudo credentials (kept alive for the entire build) ..."
    if ! sudo -v; then
        ui_err "Failed to obtain sudo credentials. The build requires sudo access."
        exit 1
    fi
    (
        sleep_pid=""
        trap '[[ -n "$sleep_pid" ]] && kill "$sleep_pid" 2>/dev/null || true; exit 0' TERM INT
        while sudo -v -n 2>/dev/null; do
            sleep 30 &
            sleep_pid=$!
            wait "$sleep_pid" 2>/dev/null || exit 0
        done
    ) </dev/null >/dev/null 2>&1 &
    SUDO_KEEPALIVE_PID=$!
}

function cleanup_sudo_keepalive() {
    if [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill -0 "$SUDO_KEEPALIVE_PID" 2>/dev/null; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    SUDO_KEEPALIVE_PID=""
}

function invoking_user_home() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
        local h
        h="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6)"
        if [[ -n "$h" ]]; then
            echo "$h"
            return 0
        fi
    fi
    echo "${HOME:-/root}"
}

function host_arch_slug() {
    case "$(uname -m)" in
        x86_64|amd64)   echo "x86_64" ;;
        aarch64|arm64)  echo "aarch64" ;;
        *)              uname -m ;;
    esac
}

# ---------------------------------------------------------------------------
# Hook loader (modloader)
# ---------------------------------------------------------------------------
function run_hooks() {
    local subdir="$1"
    local hooks_base="${HOOKS_DIR:-$SCRIPT_DIR/hooks}"
    local hooks_path="$hooks_base/$subdir"

    if [[ ! -d "$hooks_path" ]]; then
        return 0
    fi

    local hook_files=()
    local f
    while IFS= read -r -d '' f; do
        hook_files+=("$f")
    done < <(find "$hooks_path" -maxdepth 1 -name '*.sh' -print0 2>/dev/null | sort -z)

    if [[ ${#hook_files[@]} -eq 0 ]]; then
        return 0
    fi

    ui_heading "Loading hooks: $subdir (${#hook_files[@]} mod(s) found)"
    local i=0
    for f in "${hook_files[@]}"; do
        i=$((i + 1))
        local name
        name="$(basename "$f")"
        if [[ ! -x "$f" ]]; then
            ui_warn "[hook $i/${#hook_files[@]}] $name -- skipped (not executable)"
            continue
        fi
        ui_info "[hook $i/${#hook_files[@]}] Loading: $name"
        bash -e "$f"
        ui_ok "[hook $i/${#hook_files[@]}] $name"
    done
}

function run_chroot_hooks() {
    local hooks_path="/root/hooks/chroot"

    if [[ ! -d "$hooks_path" ]]; then
        return 0
    fi

    local hook_files=()
    local f
    while IFS= read -r -d '' f; do
        hook_files+=("$f")
    done < <(find "$hooks_path" -maxdepth 1 -name '*.sh' -print0 2>/dev/null | sort -z)

    if [[ ${#hook_files[@]} -eq 0 ]]; then
        return 0
    fi

    echo "=====> Loading chroot hooks (${#hook_files[@]} mod(s) found)"
    local i=0
    for f in "${hook_files[@]}"; do
        i=$((i + 1))
        local name
        name="$(basename "$f")"
        if [[ ! -x "$f" ]]; then
            echo "  WARN  [hook $i/${#hook_files[@]}] $name -- skipped (not executable)"
            continue
        fi
        echo "  info  [hook $i/${#hook_files[@]}] Loading: $name"
        bash -e "$f"
        echo "  OK    [hook $i/${#hook_files[@]}] $name"
    done
}

# ---------------------------------------------------------------------------
# Defaults, Releases, Architecture & Mirrors
# ---------------------------------------------------------------------------
function set_defaults() {
    export TARGET_ARCH_RELEASE="${TARGET_ARCH_RELEASE:-rolling}"
    export TARGET_ARCH="${TARGET_ARCH:-}"
    export TARGET_ARCH_MIRROR="${TARGET_ARCH_MIRROR:-}"
    export TARGET_KERNEL_FLAVOR="${TARGET_KERNEL_FLAVOR:-}"
    export TARGET_KERNEL_PACKAGE="${TARGET_KERNEL_PACKAGE:-}"
    export TARGET_DESKTOP="${TARGET_DESKTOP:-}"
    export TARGET_CUSTOM_DESKTOP_PKGS="${TARGET_CUSTOM_DESKTOP_PKGS:-}"
    export TARGET_DISPLAY_MANAGER="${TARGET_DISPLAY_MANAGER:-}"
    export TARGET_KDE_TIER="${TARGET_KDE_TIER:-}"
    export TARGET_MATE_EXTRAS="${TARGET_MATE_EXTRAS:-}"
    export TARGET_GNOME_EXTRAS="${TARGET_GNOME_EXTRAS:-}"
    export TARGET_BRAVE_CHANNEL="${TARGET_BRAVE_CHANNEL:-}"
    export TARGET_GPU_NVIDIA="${TARGET_GPU_NVIDIA:-}"
    export TARGET_TINY_FIRMWARE="${TARGET_TINY_FIRMWARE:-}"
    export TARGET_ISO_COMP="${TARGET_ISO_COMP:-}"
    export TARGET_NAME="${TARGET_NAME:-}"
    export TARGET_IMAGE_PROFILE="${TARGET_IMAGE_PROFILE:-}"
    export TARGET_NETWORK_STACK="${TARGET_NETWORK_STACK:-}"
    export TARGET_SECURITY="${TARGET_SECURITY:-}"
    export TARGET_SHELL="${TARGET_SHELL:-}"
    export TARGET_EXPORT_PROFILE="${TARGET_EXPORT_PROFILE:-}"
    export TARGET_ROOT_FS="${TARGET_ROOT_FS:-}"

    if [[ "${AVB_DISTRO}" == "cachyos" ]]; then
        export GRUB_LIVEBOOT_LABEL="${GRUB_LIVEBOOT_LABEL:-Boot CachyOS Live (${TARGET_ARCH:-x86_64})}"
    else
        export GRUB_LIVEBOOT_LABEL="${GRUB_LIVEBOOT_LABEL:-Boot Arch Linux Live (${TARGET_ARCH:-x86_64})}"
    fi

    if [[ "$AVB_OUTPUT_KIND" != "iso" ]]; then
        export TARGET_FIRMWARE="${TARGET_FIRMWARE:-}"
        export TARGET_DISK_SIZE_GB="${TARGET_DISK_SIZE_GB:-}"
        export TARGET_USER_MODE="${TARGET_USER_MODE:-}"
        export TARGET_USERNAME="${TARGET_USERNAME:-}"
        export TARGET_USER_PASSWORD="${TARGET_USER_PASSWORD:-}"
        export TARGET_USER_FULLNAME="${TARGET_USER_FULLNAME:-}"
        export TARGET_HOSTNAME="${TARGET_HOSTNAME:-}"
        export TARGET_IMG_ALLOC="${TARGET_IMG_ALLOC:-}"
        export TARGET_VM_FORMATS="${TARGET_VM_FORMATS:-}"
    fi
}

function default_mirror_for_target() {
    if [[ -r /etc/pacman.d/mirrorlist ]]; then
        local first
        first="$(awk -F'= *' '/^[[:space:]]*Server[[:space:]]*=/ {print $2; exit}' /etc/pacman.d/mirrorlist | tr -d '[:space:]')"
        if [[ -n "$first" ]]; then
            echo "$first"
            return 0
        fi
    fi
    # shellcheck disable=SC2016
    echo 'https://geo.mirror.pkgbuild.com/$repo/os/$arch'
}

function resolve_mirror_default() {
    if [[ -n "${TARGET_ARCH_MIRROR:-}" ]]; then
        return 0
    fi
    export TARGET_ARCH_MIRROR
    TARGET_ARCH_MIRROR="$(default_mirror_for_target)"
}

function assert_supported_release() {
    case "${TARGET_ARCH_RELEASE:-rolling}" in
        rolling|latest|arch|cachyos)
            export TARGET_ARCH_RELEASE="rolling"
            return 0
            ;;
        *)
            ui_err "TARGET_ARCH_RELEASE must be 'rolling' (got: '${TARGET_ARCH_RELEASE:-}')."
            return 1
            ;;
    esac
}

function normalize_arch_variant() {
    local arch="${TARGET_ARCH:-x86_64}"
    arch="${arch,,}"
    case "$arch" in
        amd64|x64|x86_64) arch="x86_64" ;;
    esac
    case "$arch" in
        x86_64) ;;
        *)
            ui_err "TARGET_ARCH / --arch must be x86_64 (amd64 accepted as alias; got: '${TARGET_ARCH:-}')."
            exit 1
            ;;
    esac
    export TARGET_ARCH="$arch"
}

function normalize_desktop_variant() {
    local desktop="${TARGET_DESKTOP:-kde-plasma}"
    desktop="${desktop,,}"
    case "$desktop" in
        kde|plasma)          desktop="kde-plasma" ;;
        pop-cosmic)          desktop="cosmic" ;;
        i3wm|i3-wm)          desktop="i3" ;;
        xfce4)               desktop="xfce" ;;
        dde)                 desktop="deepin" ;;
        tiny|tiny-cli|tinycore)
            export TARGET_IMAGE_PROFILE="tiny"
            desktop="cli"
            ;;
        gaming|steamos|deck)
            export TARGET_IMAGE_PROFILE="gaming"
            desktop="${TARGET_GAMING_DESKTOP:-kde-plasma}"
            ;;
    esac
    if is_cli_like_profile; then
        desktop="cli"
    fi
    if [[ ! "$desktop" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
        ui_err "TARGET_DESKTOP must be a valid desktop/WM slug (got: '${TARGET_DESKTOP:-}')."
        exit 1
    fi
    export TARGET_DESKTOP="$desktop"
}

function default_target_name() {
    local prefix="archlinux"
    [[ "$AVB_DISTRO" == "cachyos" ]] && prefix="cachyos"
    local flavor kind_tag=""
    if is_tiny_profile; then
        flavor="tiny"
    elif is_gaming_profile; then
        flavor="steamos-gaming"
    elif [[ "${TARGET_IMAGE_PROFILE:-desktop}" == "cli" ]]; then
        flavor="cli"
    else
        flavor="${TARGET_DESKTOP:-kde-plasma}"
    fi
    if [[ "$AVB_OUTPUT_KIND" != "iso" ]]; then
        kind_tag="-${AVB_IMAGE_KIND}"
    fi
    echo "${prefix}-${ISO_VERSION_DATE}-${flavor}${kind_tag}-${TARGET_ARCH:-x86_64}"
}

function is_cachyos_kernel_flavor() {
    case "${1:-}" in
        cachyos|cachyos-lts|cachyos-bore|cachyos-bmq|cachyos-deckify|cachyos-hardened)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

function set_target_kernel_package_from_flavor() {
    if [[ -n "${TARGET_KERNEL_PACKAGE:-}" ]]; then
        return 0
    fi

    local def_k="linux"
    if [[ "$AVB_DISTRO" == "cachyos" ]]; then
        if is_gaming_profile; then
            def_k="cachyos-deckify"
        else
            def_k="cachyos"
        fi
    fi

    local k="${TARGET_KERNEL_FLAVOR:-$def_k}"
    case "$k" in
        linux|vanilla|generic)    export TARGET_KERNEL_PACKAGE="linux" TARGET_KERNEL_FLAVOR="linux" ;;
        lts|linux-lts)            export TARGET_KERNEL_PACKAGE="linux-lts" TARGET_KERNEL_FLAVOR="lts" ;;
        zen|linux-zen)            export TARGET_KERNEL_PACKAGE="linux-zen" TARGET_KERNEL_FLAVOR="zen" ;;
        hardened|linux-hardened)  export TARGET_KERNEL_PACKAGE="linux-hardened" TARGET_KERNEL_FLAVOR="hardened" ;;
        cachyos|linux-cachyos)    export TARGET_KERNEL_PACKAGE="linux-cachyos" TARGET_KERNEL_FLAVOR="cachyos" ;;
        cachyos-lts|linux-cachyos-lts)
            export TARGET_KERNEL_PACKAGE="linux-cachyos-lts" TARGET_KERNEL_FLAVOR="cachyos-lts"
            ;;
        cachyos-bore|linux-cachyos-bore)
            export TARGET_KERNEL_PACKAGE="linux-cachyos-bore" TARGET_KERNEL_FLAVOR="cachyos-bore"
            ;;
        cachyos-bmq|linux-cachyos-bmq)
            export TARGET_KERNEL_PACKAGE="linux-cachyos-bmq" TARGET_KERNEL_FLAVOR="cachyos-bmq"
            ;;
        cachyos-deckify|linux-cachyos-deckify)
            export TARGET_KERNEL_PACKAGE="linux-cachyos-deckify" TARGET_KERNEL_FLAVOR="cachyos-deckify"
            ;;
        cachyos-hardened|linux-cachyos-hardened)
            export TARGET_KERNEL_PACKAGE="linux-cachyos-hardened" TARGET_KERNEL_FLAVOR="cachyos-hardened"
            ;;
        *)
            ui_err "Unknown TARGET_KERNEL_FLAVOR '${k}'. Supported: linux, lts, zen, hardened, cachyos, cachyos-lts, cachyos-bore, cachyos-bmq, cachyos-deckify."
            exit 1
            ;;
    esac
}

function target_needs_cachyos_repo() {
    if [[ "$AVB_DISTRO" == "cachyos" ]] || [[ "${TARGET_CACHYOS_REPO:-0}" == "1" ]]; then
        return 0
    fi
    if is_cachyos_kernel_flavor "${TARGET_KERNEL_FLAVOR:-}"; then
        return 0
    fi
    if [[ "${TARGET_CACHYOS_SETTINGS:-0}" == "1" ]]; then
        return 0
    fi
    if ! is_cli_like_profile; then
        [[ "${TARGET_HELIUM:-1}" == "1" ]] && return 0
        [[ "$AVB_OUTPUT_KIND" == "iso" && "${TARGET_INSTALLER:-calamares}" == "calamares" ]] && return 0
        is_gaming_profile && return 0
    fi
    if [[ "${TARGET_PARU:-1}" == "1" ]] && ! is_tiny_profile; then
        # Prebuilt paru in [cachyos] avoids compiling rust crates from AUR
        [[ "${TARGET_CACHYOS_PREBUILT_PARU:-1}" == "1" ]] && return 0
    fi
    return 1
}

OBS_JIM_KEY_FPR="91F717DA7E7FF8534267DA07A49FE48E5672212E"
OBS_JIM_KEY_ID="A49FE48E5672212E"
OBS_JIM_KEY_URL="https://downloadcontent.opensuse.org/repositories/home:/jimed-rand:/archlinux/Arch/x86_64/home_jimed-rand_archlinux_Arch.key"

function target_needs_obs_jim_repo() {
    [[ "${TARGET_OBS_JIM_REPO:-0}" == "1" || "${TARGET_VMWARE_WORKSTATION:-0}" == "1" ]]
}

function obs_jim_bootstrap_host_keys() {
    if pacman-key --list-keys "$OBS_JIM_KEY_FPR" >/dev/null 2>&1; then
        return 0
    fi
    echo "=====> Importing home:jimed-rand OBS PGP key (${OBS_JIM_KEY_ID}) into host keyring ..."
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$OBS_JIM_KEY_URL" | host_priv pacman-key --add -
    else
        host_priv pacman-key --recv-keys "$OBS_JIM_KEY_FPR" --keyserver hkps://keyserver.ubuntu.com
    fi
    host_priv pacman-key --lsign-key "$OBS_JIM_KEY_FPR"
}

function obs_jim_setup_target_keyring() {
    echo "=====> home:jimed-rand OBS: configuring keyring inside target ..."
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$OBS_JIM_KEY_URL" | pacman-key --add - >/dev/null
    else
        pacman-key --recv-keys "$OBS_JIM_KEY_FPR" --keyserver hkps://keyserver.ubuntu.com >/dev/null
    fi
    pacman-key --lsign-key "$OBS_JIM_KEY_FPR" >/dev/null
}

# ---------------------------------------------------------------------------
# Pacman configuration & package installation helpers
# ---------------------------------------------------------------------------
function write_clean_mirrorlist() {
    local dest="$1"
    local mirror="${TARGET_ARCH_MIRROR:-$(default_mirror_for_target)}"
    local existing_servers=""
    if [[ -r /etc/pacman.d/mirrorlist ]]; then
        existing_servers="$(awk '/^[[:space:]]*Server[[:space:]]*=/ {print}' /etc/pacman.d/mirrorlist | grep -vF "$mirror" | head -n 8 || true)"
    fi
    mkdir -p "$(dirname "$dest")"
    {
        echo "## Generated by archiso-builder"
        printf 'Server = %s\n' "$mirror"
        if [[ -n "$existing_servers" ]]; then
            printf '%s\n' "$existing_servers"
        fi
        if [[ "$mirror" != *'geo.mirror.pkgbuild.com'* ]]; then
            # shellcheck disable=SC2016
            echo 'Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch'
            # shellcheck disable=SC2016
            echo 'Server = https://fastly.mirror.pkgbuild.com/$repo/os/$arch'
        fi
    } > "$dest"
}

function generate_target_pacman_conf() {
    local out_file="$1"
    local mirrorlist_path="${2:-/etc/pacman.d/mirrorlist}"
    local cachyos_ml_path="${3:-/etc/pacman.d/cachyos-mirrorlist}"
    local include_noextract="${4:-0}"

    mkdir -p "$(dirname "$out_file")"
    {
        cat <<'EOF'
# Generated by archiso-builder
[options]
HoldPkg     = pacman glibc
Architecture = x86_64
Color
ILoveCandy
CheckSpace
VerbosePkgLists
ParallelDownloads = 5
SigLevel    = Required DatabaseOptional
LocalFileSigLevel = Optional
EOF
        if [[ "$include_noextract" == "1" ]] && is_tiny_profile; then
            tiny_noextract_lines
        fi

        echo ""
        if [[ "$AVB_DISTRO" == "cachyos" ]]; then
            cat <<EOF
[cachyos]
Include = ${cachyos_ml_path}

EOF
        fi

        cat <<EOF
[core]
Include = ${mirrorlist_path}

[extra]
Include = ${mirrorlist_path}
EOF

        if [[ "${TARGET_MULTILIB:-1}" == "1" ]]; then
            cat <<EOF

[multilib]
Include = ${mirrorlist_path}
EOF
        fi

        if [[ "$AVB_DISTRO" != "cachyos" ]] && target_needs_cachyos_repo; then
            cat <<EOF

# Selective [cachyos] repo placed BELOW [core]/[extra]/[multilib] so core Arch
# packages always remain pure Vanilla Arch Linux.
[cachyos]
Include = ${cachyos_ml_path}
EOF
        fi

        if target_needs_obs_jim_repo; then
            cat <<'EOF'

[home_jimed-rand_archlinux_Arch]
Server = https://downloadcontent.opensuse.org/repositories/home:/jimed-rand:/archlinux/Arch/x86_64/
Server = https://download.opensuse.org/repositories/home:/jimed-rand:/archlinux/Arch/x86_64/
SigLevel = Optional TrustAll
EOF
        fi
    } > "$out_file"
}

function pacman_install_available() {
    local label="$1"
    shift

    local pkg
    local -a installable=()
    local -a skipped=()

    for pkg in "$@"; do
        [[ -n "$pkg" ]] || continue
        if pacman -Si "$pkg" >/dev/null 2>&1; then
            installable+=("$pkg")
        else
            skipped+=("$pkg")
        fi
    done

    (( ${#skipped[@]} )) && echo "=====> ${label}: skipping unavailable packages: ${skipped[*]}"
    if (( ${#installable[@]} )); then
        echo "=====> ${label}: installing ${installable[*]}"
        pacman -S --noconfirm --needed "${installable[@]}"
    else
        echo "=====> ${label}: no installable packages found"
    fi
}

function ensure_aur_builder_user() {
    if ! id aurbuilder >/dev/null 2>&1; then
        useradd -m -s /bin/bash -G wheel aurbuilder
    fi
    install -d /etc/sudoers.d
    cat <<'EOF' > /etc/sudoers.d/99-avb-aurbuilder
aurbuilder ALL=(ALL:ALL) NOPASSWD: ALL
EOF
    chmod 0440 /etc/sudoers.d/99-avb-aurbuilder
}

function remove_aur_builder_user() {
    rm -f /etc/sudoers.d/99-avb-aurbuilder
    if id aurbuilder >/dev/null 2>&1; then
        userdel -r aurbuilder 2>/dev/null || userdel aurbuilder 2>/dev/null || true
    fi
}

function install_paru_helper() {
    if [[ "${TARGET_PARU:-1}" != "1" ]]; then
        echo "=====> paru AUR helper: skipped (TARGET_PARU=0)"
        return 0
    fi
    if command -v paru >/dev/null 2>&1; then
        echo "=====> paru AUR helper: already installed"
        return 0
    fi

    echo "=====> paru AUR helper: installing ..."
    if pacman -Si cachyos/paru >/dev/null 2>&1; then
        pacman -S --noconfirm --needed cachyos/paru
        return 0
    fi
    if pacman -Si paru >/dev/null 2>&1; then
        pacman -S --noconfirm --needed paru
        return 0
    fi

    # Fallback: build paru-bin from AUR under temporary aurbuilder
    pacman -S --noconfirm --needed base-devel git curl
    ensure_aur_builder_user
    su - aurbuilder -c '
        set -euo pipefail
        rm -rf /tmp/paru-bin
        git clone --depth 1 https://aur.archlinux.org/paru-bin.git /tmp/paru-bin
        cd /tmp/paru-bin
        makepkg -si --noconfirm
        rm -rf /tmp/paru-bin
    '
}

function install_aur_packages() {
    local label="$1"
    shift
    (( $# > 0 )) || return 0

    if ! command -v paru >/dev/null 2>&1; then
        install_paru_helper
    fi
    if ! command -v paru >/dev/null 2>&1; then
        echo "  WARN  ${label}: paru unavailable; skipping AUR packages: $*" >&2
        return 0
    fi

    pacman -S --noconfirm --needed base-devel git
    ensure_aur_builder_user
    echo "=====> ${label} (AUR via paru): installing $*"
    local pkg
    for pkg in "$@"; do
        su - aurbuilder -c "paru -S --noconfirm --needed --skipreview --batchinstall $(printf '%q' "$pkg")" || \
            echo "  WARN  AUR package '${pkg}' failed to build/install — continuing." >&2
    done
}

# ---------------------------------------------------------------------------
# Desktop Environments, Window Managers, Display Managers & Browsers
# ---------------------------------------------------------------------------
function resolve_default_dm_for_desktop() {
    local desktop="${1:-kde-plasma}"
    case "$desktop" in
        gnome|gnome-flashback|phosh) echo "gdm" ;;
        cosmic)                      echo "cosmic-greeter" ;;
        kde-plasma|lxqt|hyprland|niri|wayfire|miracle-wm|cutefish|lumina|paperde|thedesk)
            echo "sddm" ;;
        sway|river|labwc|mangowm|dwl|pinnacle-comp)
            echo "greetd" ;;
        xfce|cinnamon|budgie|mate|lxde|deepin|pantheon|enlightenment|ukui|sugar|i3|bspwm|awesome|qtile|openbox|fluxbox|icewm|jwm|windowmaker|fvwm3|herbstluftwm|xmonad|swayfx|dwm|leftwm|spectrwm|berry|cwm|afterstep|windowlab|cde|sonicde|orbitiny|trinity)
            echo "lightdm" ;;
        *)
            echo "sddm" ;;
    esac
}

function install_display_manager() {
    local dm="${1:-auto}"
    local desktop="${2:-kde-plasma}"
    if [[ "$dm" == "auto" || -z "$dm" ]]; then
        dm="$(resolve_default_dm_for_desktop "$desktop")"
    fi
    [[ "$dm" == "none" ]] && { echo "=====> Display Manager: none"; return 0; }

    echo "=====> Display Manager: installing & enabling '${dm}' ..."
    case "$dm" in
        sddm)
            pacman -S --noconfirm --needed extra/sddm || pacman -S --noconfirm --needed sddm
            if [[ "$AVB_DISTRO" != "cachyos" ]]; then
                pacman_install_available "SDDM Breeze theme" breeze
            fi
            install -d /etc/sddm.conf.d
            cat <<'EOF' > /etc/sddm.conf.d/10-theme.conf
[Theme]
Current=breeze
EOF
            systemctl enable sddm.service
            ;;
        gdm)
            pacman -S --noconfirm --needed gdm
            systemctl enable gdm.service
            ;;
        lightdm)
            pacman -S --noconfirm --needed lightdm lightdm-gtk-greeter
            systemctl enable lightdm.service
            ;;
        cosmic-greeter)
            pacman -S --noconfirm --needed cosmic-greeter
            systemctl enable cosmic-greeter.service
            ;;
        plasma-login-manager)
            pacman -S --noconfirm --needed plasma-login-manager
            systemctl enable plasmalogin.service || systemctl enable plasma-login-manager.service || true
            ;;
        lxdm)
            pacman -S --noconfirm --needed lxdm
            systemctl enable lxdm.service
            ;;
        ly)
            pacman -S --noconfirm --needed ly
            systemctl enable ly@tty2.service || systemctl enable ly.service || true
            ;;
        greetd)
            pacman -S --noconfirm --needed greetd greetd-tuigreet
            systemctl enable greetd.service
            ;;
        lemurs)
            pacman -S --noconfirm --needed lemurs
            systemctl enable lemurs.service
            ;;
        emptty)
            pacman -S --noconfirm --needed emptty
            systemctl enable emptty.service
            ;;
        *)
            echo "  WARN  Unknown display manager '${dm}'; falling back to sddm." >&2
            pacman -S --noconfirm --needed sddm
            systemctl enable sddm.service
            ;;
    esac
    systemctl set-default graphical.target >/dev/null 2>&1 || true
}

function install_gpu_graphics_stack() {
    is_cli_like_profile && return 0
    echo "=====> Graphics stack: Mesa (AMD RADV + Intel ANV + Vulkan) + PipeWire audio ..."
    local -a gfx_pkgs=(
        mesa
        vulkan-icd-loader
        vulkan-radeon
        vulkan-intel
        vulkan-nouveau
        mesa-utils
        pipewire
        pipewire-pulse
        pipewire-alsa
        wireplumber
        xdg-desktop-portal
        xdg-user-dirs
        noto-fonts
        noto-fonts-emoji
        ttf-dejavu
        ttf-liberation
    )
    if [[ "${TARGET_MULTILIB:-1}" == "1" ]]; then
        gfx_pkgs+=(lib32-mesa lib32-vulkan-icd-loader lib32-vulkan-radeon lib32-vulkan-intel)
    fi
    pacman_install_available "Graphics & Audio stack" "${gfx_pkgs[@]}"

    case "${TARGET_GPU_NVIDIA:-none}" in
        none|"")
            echo "=====> NVIDIA drivers: none (open Mesa/RADV/ANV/NVK stack)"
            ;;
        open)
            echo "=====> NVIDIA drivers: nvidia-open-dkms + nvidia-utils"
            if is_cachyos_kernel_flavor "${TARGET_KERNEL_FLAVOR:-}" && pacman -Si cachyos/dkms >/dev/null 2>&1; then
                pacman -S --noconfirm --needed cachyos/dkms
            fi
            pacman -S --noconfirm --needed "${TARGET_KERNEL_PACKAGE}-headers" nvidia-open-dkms nvidia-utils
            if [[ "${TARGET_MULTILIB:-1}" == "1" ]]; then
                pacman_install_available "NVIDIA 32-bit" lib32-nvidia-utils
            fi
            ;;
        proprietary)
            echo "=====> NVIDIA drivers: nvidia-dkms + nvidia-utils"
            if is_cachyos_kernel_flavor "${TARGET_KERNEL_FLAVOR:-}" && pacman -Si cachyos/dkms >/dev/null 2>&1; then
                pacman -S --noconfirm --needed cachyos/dkms
            fi
            pacman_install_available "NVIDIA proprietary" "${TARGET_KERNEL_PACKAGE}-headers" nvidia-dkms nvidia-utils
            if [[ "${TARGET_MULTILIB:-1}" == "1" ]]; then
                pacman_install_available "NVIDIA 32-bit" lib32-nvidia-utils
            fi
            ;;
        legacy)
            echo "=====> NVIDIA legacy drivers: nvidia-470xx-dkms (AUR)"
            pacman -S --noconfirm --needed "${TARGET_KERNEL_PACKAGE}-headers"
            install_aur_packages "NVIDIA 470xx legacy" nvidia-470xx-dkms nvidia-470xx-utils
            ;;
        *)
            ui_err "TARGET_GPU_NVIDIA must be none, open, proprietary, or legacy (got: '${TARGET_GPU_NVIDIA}')."
            exit 1
            ;;
    esac
}

function install_desktop_stack() {
    local desktop="${TARGET_DESKTOP:-kde-plasma}"
    local dm="${TARGET_DISPLAY_MANAGER:-auto}"
    [[ "$desktop" == "cli" ]] && return 0

    install_gpu_graphics_stack

    echo "=====> Desktop/WM flavor: ${desktop}"
    case "$desktop" in
        kde-plasma)
            case "${TARGET_KDE_TIER:-standard}" in
                minimal)
                    pacman -S --noconfirm --needed plasma-desktop konsole dolphin kate ark kscreen plasma-nm plasma-pa sddm breeze
                    ;;
                standard)
                    pacman -S --noconfirm --needed plasma-meta konsole dolphin kate ark spectacle gwenview okular kcalc discover flatpak-kcm
                    ;;
                full)
                    pacman -S --noconfirm --needed plasma-meta kde-applications-meta
                    ;;
                *)
                    ui_err "TARGET_KDE_TIER must be minimal, standard, or full (got: '${TARGET_KDE_TIER}')."
                    exit 1
                    ;;
            esac
            ;;
        gnome)
            pacman -S --noconfirm --needed gnome gnome-console gnome-tweaks
            if [[ "${TARGET_GNOME_EXTRAS:-0}" == "1" ]]; then
                pacman_install_available "GNOME Extras" gnome-extra
            fi
            ;;
        gnome-flashback)
            pacman -S --noconfirm --needed gnome-flashback gnome-panel gnome-terminal metacity nautilus xorg-server
            ;;
        cosmic)
            pacman -S --noconfirm --needed cosmic cosmic-greeter
            ;;
        xfce)
            pacman -S --noconfirm --needed xfce4 xfce4-goodies gvfs gvfs-mtp thunar-archive-plugin file-roller pavucontrol network-manager-applet xorg-server
            ;;
        cinnamon)
            pacman -S --noconfirm --needed cinnamon nemo-fileroller gnome-terminal system-config-printer gnome-screenshot xorg-server
            ;;
        budgie)
            pacman -S --noconfirm --needed budgie-desktop budgie-desktop-view budgie-backgrounds budgie-control-center gnome-terminal nautilus network-manager-applet xorg-server
            ;;
        mate)
            pacman -S --noconfirm --needed mate network-manager-applet xorg-server
            if [[ "${TARGET_MATE_EXTRAS:-0}" == "1" ]]; then
                pacman_install_available "MATE Extras" mate-extra
            fi
            ;;
        lxqt)
            pacman -S --noconfirm --needed lxqt breeze-icons network-manager-applet xorg-server
            ;;
        lxde)
            pacman -S --noconfirm --needed lxde xorg-server network-manager-applet
            ;;
        deepin)
            pacman -S --noconfirm --needed deepin deepin-terminal xorg-server
            ;;
        pantheon)
            pacman -S --noconfirm --needed pantheon xorg-server
            ;;
        enlightenment)
            pacman -S --noconfirm --needed enlightenment terminology xorg-server
            ;;
        ukui)
            pacman -S --noconfirm --needed ukui xorg-server
            ;;
        phosh)
            pacman -S --noconfirm --needed phosh gnome-console
            ;;
        sugar)
            pacman -S --noconfirm --needed sugar sugar-fructose xorg-server
            ;;
        hyprland)
            pacman -S --noconfirm --needed hyprland kitty waybar wofi dunst polkit-kde-agent xdg-desktop-portal-hyprland xorg-xwayland qt5-wayland qt6-wayland grim slurp
            ;;
        sway)
            pacman -S --noconfirm --needed sway foot waybar wmenu swaybg swaylock mako xdg-desktop-portal-wlr xorg-xwayland grim slurp
            ;;
        niri)
            pacman -S --noconfirm --needed niri foot waybar fuzzel mako xdg-desktop-portal-gnome xorg-xwayland
            ;;
        river)
            pacman -S --noconfirm --needed river foot waybar fuzzel mako xdg-desktop-portal-wlr xorg-xwayland
            ;;
        wayfire)
            pacman -S --noconfirm --needed wayfire wf-shell foot wcm xorg-xwayland
            ;;
        labwc)
            pacman -S --noconfirm --needed labwc foot waybar fuzzel mako xorg-xwayland
            ;;
        weston)
            pacman -S --noconfirm --needed weston foot
            ;;
        cage)
            pacman -S --noconfirm --needed cage foot
            ;;
        mangowm)
            pacman_install_available "MangoWM" mangowm foot waybar fuzzel xorg-xwayland
            ;;
        i3)
            pacman -S --noconfirm --needed i3-wm i3status i3lock dmenu alacritty xorg-server xorg-xinit
            ;;
        bspwm)
            pacman -S --noconfirm --needed bspwm sxhkd polybar dmenu alacritty xorg-server xorg-xinit
            ;;
        awesome)
            pacman -S --noconfirm --needed awesome alacritty xorg-server xorg-xinit
            ;;
        qtile)
            pacman -S --noconfirm --needed qtile alacritty xorg-server xorg-xinit
            ;;
        openbox)
            pacman -S --noconfirm --needed openbox obconf-qt tint2 lxappearance alacritty xorg-server xorg-xinit
            ;;
        fluxbox)
            pacman -S --noconfirm --needed fluxbox alacritty xorg-server xorg-xinit
            ;;
        icewm)
            pacman -S --noconfirm --needed icewm alacritty xorg-server xorg-xinit
            ;;
        jwm)
            pacman -S --noconfirm --needed jwm alacritty xorg-server xorg-xinit
            ;;
        windowmaker)
            pacman -S --noconfirm --needed windowmaker alacritty xorg-server xorg-xinit
            ;;
        fvwm3)
            pacman -S --noconfirm --needed fvwm3 alacritty xorg-server xorg-xinit
            ;;
        herbstluftwm)
            pacman -S --noconfirm --needed herbstluftwm polybar dmenu alacritty xorg-server xorg-xinit
            ;;
        xmonad)
            pacman -S --noconfirm --needed xmonad xmonad-contrib xmobar dmenu alacritty xorg-server xorg-xinit
            ;;
        # Unofficial AUR DEs & WMs via paru
        cutefish)      install_aur_packages "Cutefish DE" cutefish-meta; pacman -S --noconfirm --needed xorg-server ;;
        lumina)        install_aur_packages "Lumina DE" lumina-desktop; pacman -S --noconfirm --needed xorg-server ;;
        cde)           install_aur_packages "CDE" cdesktopenv; pacman -S --noconfirm --needed xorg-server ;;
        sonicde)       install_aur_packages "SonicDE" sonicde-meta; pacman -S --noconfirm --needed xorg-server ;;
        paperde)       install_aur_packages "PaperDE" paperde ;;
        thedesk)       install_aur_packages "theDesk" thedesk ;;
        orbitiny)      install_aur_packages "Orbitiny" orbitiny-desktop-bin; pacman -S --noconfirm --needed xorg-server ;;
        swayfx)        pacman -S --noconfirm --needed foot waybar wmenu xorg-xwayland; install_aur_packages "SwayFX" swayfx ;;
        dwl)           pacman -S --noconfirm --needed foot waybar xorg-xwayland; install_aur_packages "dwl" dwl ;;
        dwm)           pacman -S --noconfirm --needed alacritty dmenu xorg-server xorg-xinit; install_aur_packages "dwm" dwm ;;
        miracle-wm)    pacman -S --noconfirm --needed foot waybar xorg-xwayland; install_aur_packages "miracle-wm" miracle-wm ;;
        pinnacle-comp) pacman -S --noconfirm --needed foot xorg-xwayland; install_aur_packages "pinnacle-comp" pinnacle-comp ;;
        leftwm)        pacman -S --noconfirm --needed alacritty polybar xorg-server xorg-xinit; install_aur_packages "LeftWM" leftwm ;;
        spectrwm)      pacman -S --noconfirm --needed alacritty dmenu xorg-server xorg-xinit; install_aur_packages "spectrwm" spectrwm ;;
        berry)         pacman -S --noconfirm --needed alacritty sxhkd xorg-server xorg-xinit; install_aur_packages "berry" berry ;;
        cwm)           pacman -S --noconfirm --needed alacritty xorg-server xorg-xinit; install_aur_packages "cwm" cwm ;;
        afterstep)     pacman -S --noconfirm --needed alacritty xorg-server xorg-xinit; install_aur_packages "AfterStep" afterstep ;;
        windowlab)     pacman -S --noconfirm --needed alacritty xorg-server xorg-xinit; install_aur_packages "WindowLab" windowlab ;;
        custom)
            if [[ -z "${TARGET_CUSTOM_DESKTOP_PKGS:-}" ]]; then
                ui_err "TARGET_DESKTOP=custom requires TARGET_CUSTOM_DESKTOP_PKGS (or --custom-desktop=...)."
                exit 1
            fi
            local -a custom_list=()
            read -ra custom_list <<< "$TARGET_CUSTOM_DESKTOP_PKGS"
            pacman_install_available "Custom desktop packages" "${custom_list[@]}"
            ;;
        *)
            ui_err "Unsupported desktop/WM variant '${desktop}'."
            exit 1
            ;;
    esac

    if [[ -n "${TARGET_CUSTOM_DESKTOP_PKGS:-}" && "$desktop" != "custom" ]]; then
        local -a extra_list=()
        read -ra extra_list <<< "$TARGET_CUSTOM_DESKTOP_PKGS"
        pacman_install_available "Additional custom desktop packages" "${extra_list[@]}"
    fi

    cachyos_install_desktop_settings
    install_display_manager "$dm" "$desktop"
}

function install_gaming_steamos_stack() {
    is_gaming_profile || return 0
    echo "=====> Gaming / SteamOS Deck Mode stack (profile=gaming) ..."

    local -a base_gaming=(
        steam
        gamescope
        gamemode
        mangohud
        goverlay
        lutris
        umu-launcher
        wine-staging
        winetricks
        vulkan-tools
        scx-scheds
    )
    if [[ "${TARGET_MULTILIB:-1}" == "1" ]]; then
        base_gaming+=(lib32-gamemode lib32-mangohud)
    fi
    pacman_install_available "Official Arch Gaming stack" "${base_gaming[@]}"

    # CachyOS / Deckify packages (works on both CachyOS and Vanilla Arch when [cachyos] is enabled)
    if grep -q '^\[cachyos\]' /etc/pacman.conf 2>/dev/null; then
        cachyos_install_gaming_stack
    else
        install_aur_packages "Deck Mode / Gaming AUR extras" \
            gamescope-session-steam-git protonup-qt heroic-games-launcher-bin
    fi

    # Arch Wiki Gaming kernel & runtime tuning (Arch Wiki §5 & §10)
    install -d /etc/sysctl.d /etc/udev/rules.d /etc/security/limits.d /usr/local/bin /usr/share/applications
    cat <<'EOF' > /etc/sysctl.d/80-gamecompatibility.conf
# Arch Wiki Gaming / SteamOS compatibility tuning
vm.max_map_count = 2147483642
kernel.split_lock_mitigate = 0
vm.swappiness = 10
EOF
    cat <<'EOF' > /etc/udev/rules.d/99-ntsync.rules
KERNEL=="ntsync", MODE="0660", TAG+="uaccess"
EOF
    cat <<'EOF' > /etc/security/limits.d/99-gaming-realtime.conf
@wheel soft memlock 2147484
@wheel hard memlock 2147484
@gamemode - nice -10
EOF

    # Switch-to-Desktop & Return-to-Game-Mode helpers
    cat <<'EOF' > /usr/local/bin/steamos-switch-to-desktop
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${GAMESCOPE_WAYLAND_DISPLAY:-}" ] || pgrep -x gamescope >/dev/null 2>&1; then
    systemctl --user stop gamescope-session.service 2>/dev/null || true
    pkill -TERM gamescope 2>/dev/null || true
fi
echo "Switching to Desktop Mode..."
EOF
    chmod 0755 /usr/local/bin/steamos-switch-to-desktop

    cat <<'EOF' > /usr/local/bin/steamos-session-select
#!/usr/bin/env bash
# Allows switching between Gamescope Deck UI and Desktop Mode cleanly
set -euo pipefail
target="${1:-desktop}"
if [ "$target" = "gamescope" ] || [ "$target" = "steamos" ]; then
    exec gamescope-session-plus steam 2>/dev/null || exec gamescope -e -- steam -gamepadui -steamos3
else
    exec /usr/local/bin/steamos-switch-to-desktop
fi
EOF
    chmod 0755 /usr/local/bin/steamos-session-select

    cat <<'EOF' > /usr/share/applications/steamos-gamemode.desktop
[Desktop Entry]
Type=Application
Name=Return to Gaming Mode (Gamescope)
Comment=Launch Steam Big Picture inside Gamescope microcompositor
Exec=gamescope -e -f -- steam -gamepadui
Icon=steam
Terminal=false
Categories=Game;
EOF

    # Create a Wayland session entry for Gamescope Deck Mode if missing
    install -d /usr/share/wayland-sessions
    if [[ ! -f /usr/share/wayland-sessions/gamescope-session.desktop ]]; then
        local gs_exec="/usr/bin/gamescope-session-plus steam"
        if [[ ! -x /usr/bin/gamescope-session-plus ]]; then
            gs_exec="/usr/bin/gamescope -e -f -- /usr/bin/steam -gamepadui"
        fi
        cat <<EOF > /usr/share/wayland-sessions/gamescope-session.desktop
[Desktop Entry]
Name=SteamOS / Gamescope Deck Mode
Comment=Steam Big Picture microcompositor session
Exec=${gs_exec}
Type=Application
DesktopNames=gamescope
EOF
    fi
}

function install_desktop_browsers() {
    is_cli_like_profile && return 0
    echo "=====> Desktop browsers (Firefox + Helium default, optional Brave / LibreWolf / Chromium / Vivaldi / Thunderbird) ..."

    if [[ "${TARGET_FIREFOX:-1}" == "1" ]]; then
        pacman -S --noconfirm --needed firefox
    fi
    if [[ "${TARGET_HELIUM:-1}" == "1" ]]; then
        if pacman -Si helium-browser-bin >/dev/null 2>&1; then
            pacman -S --noconfirm --needed helium-browser-bin
        else
            install_aur_packages "Helium browser" helium-browser-bin
        fi
    fi
    case "${TARGET_BRAVE_CHANNEL:-none}" in
        none|"") ;;
        release) install_aur_packages "Brave Stable" brave-bin ;;
        origin)  install_aur_packages "Brave Nightly/Origin" brave-nightly-bin ;;
        *)
            ui_err "TARGET_BRAVE_CHANNEL must be none, release, or origin (got: '${TARGET_BRAVE_CHANNEL}')."
            exit 1
            ;;
    esac
    if [[ "${TARGET_LIBREWOLF:-0}" == "1" ]]; then install_aur_packages "LibreWolf" librewolf-bin; fi
    if [[ "${TARGET_CHROMIUM:-0}" == "1" ]]; then pacman -S --noconfirm --needed chromium; fi
    if [[ "${TARGET_VIVALDI:-0}" == "1" ]]; then pacman -S --noconfirm --needed vivaldi; fi
    if [[ "${TARGET_THUNDERBIRD:-0}" == "1" ]]; then pacman -S --noconfirm --needed thunderbird; fi
}

function customize_image() {
    # Base Pacman QoL & zram-generator
    if ! is_tiny_profile; then
        pacman_install_available "Arch conveniences" zram-generator bash-completion
        if [[ "${TARGET_GRML_ZSH:-1}" == "1" ]]; then
            pacman_install_available "Zsh + grml-zsh-config" zsh grml-zsh-config
        fi
        if [[ -f /usr/lib/systemd/system/paccache.timer ]] || pacman -Si pacman-contrib >/dev/null 2>&1; then
            pacman_install_available "pacman-contrib" pacman-contrib
            systemctl enable paccache.timer >/dev/null 2>&1 || true
        fi
    fi

    # Configure zram-generator (Arch Wiki §9 / §5 recommendation)
    if pacman -Qq zram-generator >/dev/null 2>&1; then
        install -d /etc/systemd
        if [[ ! -f /etc/systemd/zram-generator.conf ]]; then
            cat <<'EOF' > /etc/systemd/zram-generator.conf
# Configured by archiso-builder
[zram0]
zram-size = min(ram / 2, 4096)
compression-algorithm = zstd
EOF
        fi
    fi

    # Install AUR helper (paru) before AUR desktop/browser installs
    if ! is_tiny_profile || [[ "${TARGET_PARU:-0}" == "1" ]]; then
        install_paru_helper
    fi

    if is_cli_like_profile; then
        echo "=====> profile: ${TARGET_IMAGE_PROFILE} -- no desktop environment installed"
    else
        install_desktop_stack
        install_gaming_steamos_stack
        install_desktop_browsers
    fi

    # Flatpak + Flathub on graphical builds
    if ! is_cli_like_profile; then
        pacman_install_available "Flatpak" flatpak
        if command -v flatpak >/dev/null 2>&1; then
            flatpak remote-add --if-not-exists --system flathub \
                https://dl.flathub.org/repo/flathub.flatpakrepo 2>/dev/null || true
        fi
    fi

    # Btrfs snapshot stack (openSUSE-style Snapper + snap-pac + grub-btrfs)
    if ! is_tiny_profile && [[ "${TARGET_BTRFS_SNAPSHOTS:-1}" == "1" ]]; then
        pacman_install_available "openSUSE-style Btrfs snapshot tools" btrfs-progs snapper snap-pac grub-btrfs inotify-tools
    fi

    # Security: AppArmor opt-in
    if [[ "${TARGET_SECURITY:-none}" == "apparmor" ]]; then
        echo "=====> Security (LSM): installing & enabling AppArmor"
        pacman -S --noconfirm --needed apparmor
        systemctl enable apparmor.service
        install -d /etc/default/grub.d
        cat <<'EOF' > /etc/default/grub.d/60-apparmor.cfg
# AppArmor LSM kernel parameters (managed by archiso-builder)
GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} lsm=landlock,lockdown,yama,integrity,apparmor,bpf"
EOF
    fi
    if [[ -f /root/arch-apparmor-migrate ]]; then
        install -m 0755 /root/arch-apparmor-migrate /usr/local/bin/arch-apparmor-migrate
    fi

    # VMware Workstation (from jimed-rand OBS repo) & VM guest agents
    if [[ "${TARGET_VMWARE_WORKSTATION:-0}" == "1" ]] && ! is_cli_like_profile; then
        echo "=====> VMware Workstation: installing vmware-workstation-jim from OBS repo"
        if is_cachyos_kernel_flavor "${TARGET_KERNEL_FLAVOR:-}" && pacman -Si cachyos/dkms >/dev/null 2>&1; then
            pacman -S --noconfirm --needed cachyos/dkms
        fi
        pacman -S --noconfirm --needed "${TARGET_KERNEL_PACKAGE}-headers"
        pacman_install_available "VMware Workstation" vmware-workstation-jim
        systemctl enable vmware-networks.path vmware-usbarbitrator.path vmware-networks.service vmware-usbarbitrator.service >/dev/null 2>&1 || true
    fi
    if [[ "${TARGET_GUEST_AGENTS:-0}" == "1" ]] && ! is_tiny_profile; then
        pacman_install_available "VM Guest Agents" qemu-guest-agent open-vm-tools spice-vdagent
        systemctl enable qemu-guest-agent.service vmtoolsd.service >/dev/null 2>&1 || true
    fi

    # Optional services
    if [[ "${TARGET_OPENSSH_SERVER:-0}" == "1" ]]; then
        echo "=====> OpenSSH server: pre-installing & enabling sshd"
        pacman -S --noconfirm --needed openssh
        systemctl enable sshd.service
    fi
    if [[ "${TARGET_FWUPD:-0}" == "1" ]]; then
        pacman_install_available "fwupd" fwupd
    fi
    if [[ "${TARGET_COCKPIT:-0}" == "1" ]]; then
        pacman_install_available "Cockpit" cockpit cockpit-storaged cockpit-networkmanager
        systemctl enable cockpit.socket >/dev/null 2>&1 || true
    fi
    if [[ "${TARGET_REFLECTOR:-0}" == "1" ]]; then
        pacman_install_available "Reflector" reflector
        systemctl enable reflector.timer >/dev/null 2>&1 || true
    fi
    if [[ "${TARGET_BLUETOOTH:-0}" == "1" ]] && ! is_tiny_profile; then
        pacman_install_available "Bluetooth" bluez bluez-utils
        systemctl enable bluetooth.service >/dev/null 2>&1 || true
    fi

    # Core CLI tools + Tiny Core suite
    if is_tiny_profile; then
        pacman -S --noconfirm --needed nano less iproute2 iputils
        install_tiny_core_suite
    else
        pacman_install_available "CLI utilities" git vim nano less fastfetch btop htop rsync curl wget
    fi

    # Ensure /etc/default/grub sources /etc/default/grub.d/*.cfg on Arch
    if [[ -f /etc/default/grub ]] && ! grep -q '/etc/default/grub\.d' /etc/default/grub; then
        install -d /etc/default/grub.d
        cat <<'EOF' >> /etc/default/grub

for _cfg in /etc/default/grub.d/*.cfg; do
    if [ -r "$_cfg" ]; then . "$_cfg"; fi
done
EOF
    fi

    cachyos_install_performance_stack
    cachyos_configure_os_branding
}

# ---------------------------------------------------------------------------
# Workspace, mounts, package cache, cleanup
# ---------------------------------------------------------------------------
function check_host_user() {
    if [[ "$(uname -s)" == "Darwin" ]]; then
        ui_err "Direct execution of ${SCRIPT_NAME} on macOS is unsupported (Linux pacstrap/arch-chroot/loop tools are required)."
        ui_info "Run './start-here.sh' from the repository root instead -- it launches an Arch Linux container."
        exit 1
    fi

    if ! command -v pacman >/dev/null 2>&1; then
        ui_err "pacman was not found. Run on Arch Linux / CachyOS (or via './start-here.sh' inside Docker)."
        exit 1
    fi
}

function resolve_package_cache_dir() {
    if [[ -n "${AVB_PACMAN_CACHE_SUFFIX:-}" ]]; then
        local base_cache
        if [[ -n "${XDG_CACHE_HOME:-}" ]]; then
            base_cache="${XDG_CACHE_HOME%/}"
        else
            base_cache="$(invoking_user_home)/.cache"
        fi
        echo "${base_cache}/archiso-builder/pkg-cache-${AVB_PACMAN_CACHE_SUFFIX}"
    elif [[ -d /var/cache/pacman/pkg ]]; then
        # Reuse host Pacman cache to save bandwidth and disk space (essential on low-storage hosts)
        echo "/var/cache/pacman/pkg"
    else
        local base_cache
        base_cache="$(invoking_user_home)/.cache"
        echo "${base_cache}/archiso-builder/pkg-cache"
    fi
}

function mount_package_cache() {
    local cache_dir chroot_pkg_cache
    cache_dir="$(resolve_package_cache_dir)"
    chroot_pkg_cache="$WORKSPACE_CHROOT/var/cache/pacman/pkg"

    host_priv mkdir -p "$cache_dir"
    host_priv mkdir -p "$chroot_pkg_cache"

    if mountpoint -q "$chroot_pkg_cache" 2>/dev/null; then
        PKG_CACHE_MOUNTED=1
        return 0
    fi

    ui_info "Bind-mounting Pacman package cache: $cache_dir"
    host_priv mount --bind "$cache_dir" "$chroot_pkg_cache"
    host_priv mount --make-private "$chroot_pkg_cache"
    PKG_CACHE_MOUNTED=1
}

function unmount_package_cache() {
    if [[ -n "${WORKSPACE_CHROOT:-}" ]]; then
        local chroot_pkg_cache="$WORKSPACE_CHROOT/var/cache/pacman/pkg"
        if mountpoint -q "$chroot_pkg_cache" 2>/dev/null; then
            host_priv umount "$chroot_pkg_cache" 2>/dev/null || host_priv umount -l "$chroot_pkg_cache" 2>/dev/null || true
        fi
    fi
    PKG_CACHE_MOUNTED=0
}

function ensure_workspace_root() {
    host_priv mkdir -p "$WORKSPACE_DIR"
}

function clean_workspace() {
    unmount_package_cache || true
    chroot_exit_teardown || true
    if [[ -e "${WORKSPACE_DIR:-}" ]]; then
        echo "=====> removing workspace ..."
        host_priv rm -rf "$WORKSPACE_DIR"
    fi
}

function chroot_enter_setup() {
    host_priv mkdir -p "$WORKSPACE_CHROOT"
    if ! mountpoint -q "$WORKSPACE_CHROOT" 2>/dev/null; then
        # Make chroot directory a mountpoint so tools inside chroot (pacman CheckSpace,
        # findmnt, grub-probe) see '/' in /proc/self/mounts (per arch-chroot(8)).
        host_priv mount --bind "$WORKSPACE_CHROOT" "$WORKSPACE_CHROOT"
        host_priv mount --make-private "$WORKSPACE_CHROOT"
    fi
    host_priv mkdir -p "$WORKSPACE_CHROOT"/{dev,dev/pts,dev/shm,proc,sys,run,tmp,etc}
    if ! mountpoint -q "$WORKSPACE_CHROOT/dev" 2>/dev/null; then
        host_priv mount --bind /dev "$WORKSPACE_CHROOT/dev"
        host_priv mount --make-private "$WORKSPACE_CHROOT/dev"
    fi
    if ! mountpoint -q "$WORKSPACE_CHROOT/dev/pts" 2>/dev/null; then
        host_priv mount -t devpts -o mode=0620,gid=5,nosuid,noexec devpts "$WORKSPACE_CHROOT/dev/pts"
    fi
    if ! mountpoint -q "$WORKSPACE_CHROOT/dev/shm" 2>/dev/null; then
        host_priv mount -t tmpfs -o mode=1777,nosuid,nodev shm "$WORKSPACE_CHROOT/dev/shm"
    fi
    if ! mountpoint -q "$WORKSPACE_CHROOT/run" 2>/dev/null; then
        host_priv mount -t tmpfs -o mode=0755,nosuid,nodev run "$WORKSPACE_CHROOT/run"
    fi
    if [[ -d /run/udev ]] && ! mountpoint -q "$WORKSPACE_CHROOT/run/udev" 2>/dev/null; then
        host_priv mkdir -p "$WORKSPACE_CHROOT/run/udev"
        host_priv mount --bind /run/udev "$WORKSPACE_CHROOT/run/udev"
        host_priv mount --make-private "$WORKSPACE_CHROOT/run/udev"
        host_priv mount -o remount,ro,bind "$WORKSPACE_CHROOT/run/udev" 2>/dev/null || true
    fi
    if ! mountpoint -q "$WORKSPACE_CHROOT/proc" 2>/dev/null; then
        host_priv mount -t proc -o nosuid,noexec,nodev proc "$WORKSPACE_CHROOT/proc"
    fi
    if ! mountpoint -q "$WORKSPACE_CHROOT/sys" 2>/dev/null; then
        host_priv mount -t sysfs -o nosuid,noexec,nodev,ro sys "$WORKSPACE_CHROOT/sys"
    fi
    host_priv chmod 1777 "$WORKSPACE_CHROOT/tmp" "$WORKSPACE_CHROOT/dev/shm" 2>/dev/null || true
    if [[ -r /etc/resolv.conf ]]; then
        host_priv cp --remove-destination -L /etc/resolv.conf "$WORKSPACE_CHROOT/etc/resolv.conf" 2>/dev/null || true
    fi
}

function chroot_exit_teardown() {
    [[ -z "${WORKSPACE_CHROOT:-}" ]] && return 0
    local _mp _rc
    for _mp in \
        "$WORKSPACE_CHROOT/dev/pts" \
        "$WORKSPACE_CHROOT/dev/shm" \
        "$WORKSPACE_CHROOT/proc" \
        "$WORKSPACE_CHROOT/sys" \
        "$WORKSPACE_CHROOT/run/udev" \
        "$WORKSPACE_CHROOT/run" \
        "$WORKSPACE_CHROOT/dev" \
        "$WORKSPACE_CHROOT"; do
        if mountpoint -q "$_mp" 2>/dev/null; then
            _rc=0
            host_priv umount "$_mp" 2>/dev/null || host_priv umount -l "$_mp" 2>/dev/null || _rc=$?
            if [[ $_rc -ne 0 ]]; then
                echo "  WARN  umount '$_mp' failed (exit $_rc); mount may be stale" >&2
            fi
        fi
    done
}

function host_abort_cleanup() {
    if [[ "${HOST_ABORT_CLEANUP_DONE:-0}" -eq 1 ]]; then
        return 0
    fi
    HOST_ABORT_CLEANUP_DONE=1
    if declare -F detach_image_loop >/dev/null 2>&1; then
        detach_image_loop || true
    fi
    unmount_package_cache || true
    chroot_exit_teardown || true
    if [[ "${ADVANCED_MODE:-0}" == "1" ]]; then
        echo "=====> [advanced] Workspace preserved at: ${WORKSPACE_DIR:-unknown}" >&2
        echo "=====> [advanced] Re-run individual stages (e.g. run_chroot) to continue." >&2
    else
        echo "=====> unmounting chroot bind mounts and removing workspace ..." >&2
        if [[ -n "${WORKSPACE_DIR:-}" ]]; then
            clean_workspace || true
        fi
    fi
}

function host_build_exit_trap() {
    local _st=$?
    cleanup_sudo_keepalive || true
    avb_cleanup_dialogrc || true
    if [[ "$_st" -ne 0 ]] && [[ "${HOST_ABORT_CLEANUP_DONE:-0}" -eq 0 ]]; then
        host_abort_cleanup
    fi
    exit "$_st"
}

function host_build_signal_trap() {
    local code="$1"
    if [[ "${HOST_ABORT_CLEANUP_DONE:-0}" -eq 1 ]]; then
        exit "$code"
    fi
    host_abort_cleanup
    exit "$code"
}

function path_on_windows_mount() {
    local path="$1" probe="$1" fs_type
    while [[ -n "$probe" && "$probe" != "/" && ! -e "$probe" ]]; do
        probe="$(dirname "$probe")"
    done
    [[ -z "$probe" ]] && probe="/"
    fs_type="$(df -T "$probe" 2>/dev/null | awk 'NR==2 {print tolower($2)}')"
    [[ "$path" == /mnt/* ]] || [[ "$path" == /media/* ]] || \
        [[ "$fs_type" == "9p" ]] || [[ "$fs_type" == "drvfs" ]]
}

function workspace_subdir_name() {
    local suffix=""
    [[ "$AVB_DISTRO" == "cachyos" ]] && suffix="-cachyos"
    case "$AVB_OUTPUT_KIND" in
        iso)       echo "workspace${suffix}" ;;
        vm)        echo "workspace${suffix}-vm" ;;
        removable) echo "workspace${suffix}-removable" ;;
    esac
}

function default_config_filename() {
    local suffix=""
    [[ "$AVB_DISTRO" == "cachyos" ]] && suffix="-cachyos"
    case "$AVB_OUTPUT_KIND" in
        iso)       echo "build${suffix}.cfg" ;;
        vm)        echo "build${suffix}-vm.cfg" ;;
        removable) echo "build${suffix}-removable.cfg" ;;
    esac
}

function resolve_workspace_paths() {
    local user_home
    user_home="$(invoking_user_home)"

    local interactive_advanced=0
    if [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled; then
        interactive_advanced=1
    fi

    local ws_parent=""
    local custom_ws="${ARCHISO_BUILDER_WORKSPACE:-${AVB_WORKSPACE:-}}"
    if [[ -n "$custom_ws" ]]; then
        ws_parent="${custom_ws%/}"
        ui_info "Workspace parent: $ws_parent" >&2
    elif [[ "${ADVANCED_MODE:-0}" == "1" ]]; then
        local ws_default="$user_home/avb-workspace"
        if [[ "$interactive_advanced" -eq 1 ]]; then
            ui_input "Workspace" "Workspace directory" "$ws_default"
            ws_parent="$UI_REPLY"
        else
            ws_parent="$ws_default"
        fi
        ws_parent="${ws_parent%/}"
    else
        ws_parent="$AVB_SYSTEM_WORKSPACE_PARENT"
    fi
    [[ -z "$ws_parent" ]] && ws_parent="/"

    if path_on_windows_mount "$ws_parent"; then
        ui_warn "$ws_parent is on a Windows/WSL mount -- pacstrap cannot run reliably there; using $AVB_SYSTEM_WORKSPACE_PARENT."
        ws_parent="$AVB_SYSTEM_WORKSPACE_PARENT"
    fi

    local ws_sub
    ws_sub="$(workspace_subdir_name)"
    if [[ -n "${AVB_RUN_ID:-}" ]]; then
        ws_sub="${ws_sub}-${AVB_RUN_ID}"
    fi
    WORKSPACE_DIR="${ws_parent%/}/${ws_sub}"
    WORKSPACE_CHROOT="$WORKSPACE_DIR/chroot"
    WORKSPACE_IMAGE="$WORKSPACE_DIR/image"

    local custom_out="${AVB_OUTPUT_DIR:-${UVB_OUTPUT_DIR:-}}"
    if [[ -n "$custom_out" ]]; then
        OUTPUT_DIR="${custom_out%/}"
        ui_info "Output directory: $OUTPUT_DIR" >&2
    elif [[ "$interactive_advanced" -eq 1 ]]; then
        ui_input "Output directory" "Output directory for the finished artifact" "$user_home"
        OUTPUT_DIR="${UI_REPLY%/}"
    else
        OUTPUT_DIR="$user_home"
    fi
    [[ -z "$OUTPUT_DIR" ]] && OUTPUT_DIR="/"

    if [[ "${TMPDIR:-}" == /mnt/* ]] || [[ "${TMPDIR:-}" == /media/* ]]; then
        export TMPDIR=/tmp
    fi
}

function ensure_output_dir() {
    if ! mkdir -p "$OUTPUT_DIR" 2>/dev/null; then
        host_priv mkdir -p "$OUTPUT_DIR"
    fi
}

# ---------------------------------------------------------------------------
# Host setup, pacstrap_base, run_chroot
# ---------------------------------------------------------------------------
function host_required_packages() {
    local -a deps=(arch-install-scripts pacman)
    case "$AVB_OUTPUT_KIND" in
        iso)       deps+=(squashfs-tools erofs-utils libisoburn dosfstools mtools grub) ;;
        removable) deps+=(parted dosfstools e2fsprogs btrfs-progs rsync xz) ;;
        vm)        deps+=(parted dosfstools e2fsprogs btrfs-progs rsync xz qemu-img) ;;
    esac
    if [[ "${RUN_MKARCHISO:-0}" == "1" ]]; then
        deps+=(archiso)
    fi
    printf '%s\n' "${deps[@]}"
}

function setup_host() {
    echo "=====> running setup_host ..."

    local -a _host_deps=()
    mapfile -t _host_deps < <(host_required_packages)

    local -a missing=()
    local d
    for d in "${_host_deps[@]}"; do
        if ! pacman -Qi "$d" >/dev/null 2>&1; then
            missing+=("$d")
        fi
    done

    if (( ${#missing[@]} == 0 )); then
        echo "=====> Host dependencies already installed. Skipping pacman installation."
    else
        echo "=====> Installing missing host dependencies: ${missing[*]}"
        host_priv pacman -Sy --noconfirm --needed "${missing[@]}"
    fi

    if target_needs_cachyos_repo; then
        cachyos_bootstrap_host_keys
    fi
    if target_needs_obs_jim_repo; then
        obs_jim_bootstrap_host_keys
    fi

    if [[ "${ADVANCED_MODE:-0}" == "1" ]] && [[ -d "$WORKSPACE_CHROOT" ]]; then
        echo "=====> [advanced] Reusing existing workspace: $WORKSPACE_DIR"
    else
        clean_workspace
        ensure_workspace_root
        host_priv mkdir -p "$WORKSPACE_CHROOT"
    fi
}

function pacstrap_base() {
    if [[ "${ADVANCED_MODE:-0}" == "1" ]] && [[ -f "$WORKSPACE_CHROOT/etc/os-release" ]]; then
        echo "=====> [advanced] Chroot already bootstrapped at $WORKSPACE_CHROOT -- skipping pacstrap_base."
        echo "=====> [advanced] Delete the workspace to force a fresh bootstrap."
        return 0
    fi

    ensure_workspace_root
    host_priv mkdir -p "$WORKSPACE_CHROOT"

    local host_pacman_conf="$WORKSPACE_DIR/host-bootstrap.pacman.conf"
    local host_mirrorlist="$WORKSPACE_DIR/host-bootstrap.mirrorlist"
    local host_cachy_mirrorlist="$WORKSPACE_DIR/host-bootstrap.cachyos-mirrorlist"

    write_clean_mirrorlist "$host_mirrorlist"
    cachyos_write_mirrorlist "$host_cachy_mirrorlist"
    generate_target_pacman_conf "$host_pacman_conf" "$host_mirrorlist" "$host_cachy_mirrorlist" 1

    local -a bootstrap_pkgs=(base sudo pacman arch-install-scripts)
    if [[ "${AVB_DISTRO}" == "cachyos" ]]; then
        bootstrap_pkgs+=(cachyos-keyring cachyos-mirrorlist)
    fi

    echo "=====> running pacstrap_base (distro=${AVB_DISTRO}, arch=${TARGET_ARCH:-x86_64}) ..."
    # Unset TMPDIR per Archiso best practice (FS#70580), use -c to reuse host pkg cache
    host_priv env -u TMPDIR pacstrap -C "$host_pacman_conf" -c -G -M "$WORKSPACE_CHROOT" "${bootstrap_pkgs[@]}"

    # Copy generated clean mirrorlists & pacman.conf into target chroot
    host_priv install -d "$WORKSPACE_CHROOT/etc/pacman.d"
    host_priv cp -f "$host_mirrorlist" "$WORKSPACE_CHROOT/etc/pacman.d/mirrorlist"
    if target_needs_cachyos_repo; then
        host_priv cp -f "$host_cachy_mirrorlist" "$WORKSPACE_CHROOT/etc/pacman.d/cachyos-mirrorlist"
    fi
    local include_noextract=0
    is_tiny_profile && include_noextract=1
    local target_pconf="$WORKSPACE_DIR/target-pacman.conf"
    generate_target_pacman_conf "$target_pconf" "/etc/pacman.d/mirrorlist" "/etc/pacman.d/cachyos-mirrorlist" "$include_noextract"
    host_priv cp -f "$target_pconf" "$WORKSPACE_CHROOT/etc/pacman.conf"
}

function run_chroot() {
    echo "=====> running run_chroot ..."

    WORKSPACE_CHROOT="$WORKSPACE_CHROOT" run_hooks pre-chroot

    chroot_enter_setup
    mount_package_cache

    host_priv cp "$SCRIPT_DIR/$SCRIPT_NAME" "$WORKSPACE_CHROOT/root/build.sh"
    host_priv chmod +x "$WORKSPACE_CHROOT/root/build.sh"
    host_priv rm -rf "$WORKSPACE_CHROOT/root/lib"
    host_priv cp -a "$SCRIPT_DIR/lib" "$WORKSPACE_CHROOT/root/lib"

    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        host_priv rm -rf "$WORKSPACE_CHROOT/root/calamares-config"
        if [[ "$AVB_DISTRO" == "arch" && -d "$SCRIPT_DIR/calamares" ]]; then
            host_priv cp -a "$SCRIPT_DIR/calamares" "$WORKSPACE_CHROOT/root/calamares-config"
        fi
        if [[ -f "$SCRIPT_DIR/cli-installer/install-system" ]]; then
            host_priv install -m 0755 "$SCRIPT_DIR/cli-installer/install-system" "$WORKSPACE_CHROOT/root/install-system"
        fi
    fi

    if [[ -f "$SCRIPT_DIR/arch-apparmor-migrate" ]]; then
        host_priv install -m 0755 "$SCRIPT_DIR/arch-apparmor-migrate" "$WORKSPACE_CHROOT/root/arch-apparmor-migrate"
    fi

    host_priv rm -rf "$WORKSPACE_CHROOT/root/hooks"
    local _hooks_base="${HOOKS_DIR:-$SCRIPT_DIR/hooks}"
    if [[ -d "$_hooks_base/chroot" ]]; then
        host_priv mkdir -p "$WORKSPACE_CHROOT/root/hooks"
        host_priv cp -a "$_hooks_base/chroot" "$WORKSPACE_CHROOT/root/hooks/chroot"
    fi

    host_priv chroot "$WORKSPACE_CHROOT" /usr/bin/env \
        SYSTEMD_IN_CHROOT=1 \
        AVB_DISTRO="${AVB_DISTRO}" \
        AVB_OUTPUT_KIND="${AVB_OUTPUT_KIND}" \
        AVB_IMAGE_KIND="${AVB_IMAGE_KIND}" \
        ISO_VERSION_DATE="${ISO_VERSION_DATE}" \
        ISO_LABEL_DATE="${ISO_LABEL_DATE}" \
        TARGET_ARCH_RELEASE="${TARGET_ARCH_RELEASE:-rolling}" \
        TARGET_ARCH_MIRROR="${TARGET_ARCH_MIRROR}" \
        TARGET_ARCH="${TARGET_ARCH:-x86_64}" \
        TARGET_MULTILIB="${TARGET_MULTILIB:-1}" \
        TARGET_CACHYOS_REPO="${TARGET_CACHYOS_REPO:-0}" \
        TARGET_OBS_JIM_REPO="${TARGET_OBS_JIM_REPO:-0}" \
        TARGET_CACHYOS_SETTINGS="${TARGET_CACHYOS_SETTINGS:-0}" \
        TARGET_SCX_SCHEDS="${TARGET_SCX_SCHEDS:-0}" \
        TARGET_KERNEL_FLAVOR="${TARGET_KERNEL_FLAVOR:-linux}" \
        TARGET_KERNEL_PACKAGE="${TARGET_KERNEL_PACKAGE:-linux}" \
        TARGET_DESKTOP="${TARGET_DESKTOP:-kde-plasma}" \
        TARGET_CUSTOM_DESKTOP_PKGS="${TARGET_CUSTOM_DESKTOP_PKGS:-}" \
        TARGET_DISPLAY_MANAGER="${TARGET_DISPLAY_MANAGER:-auto}" \
        TARGET_KDE_TIER="${TARGET_KDE_TIER:-standard}" \
        TARGET_MATE_EXTRAS="${TARGET_MATE_EXTRAS:-0}" \
        TARGET_GNOME_EXTRAS="${TARGET_GNOME_EXTRAS:-0}" \
        TARGET_GPU_NVIDIA="${TARGET_GPU_NVIDIA:-none}" \
        TARGET_HELIUM="${TARGET_HELIUM:-1}" \
        TARGET_FIREFOX="${TARGET_FIREFOX:-1}" \
        TARGET_BRAVE_CHANNEL="${TARGET_BRAVE_CHANNEL:-none}" \
        TARGET_LIBREWOLF="${TARGET_LIBREWOLF:-0}" \
        TARGET_CHROMIUM="${TARGET_CHROMIUM:-0}" \
        TARGET_VIVALDI="${TARGET_VIVALDI:-0}" \
        TARGET_THUNDERBIRD="${TARGET_THUNDERBIRD:-0}" \
        TARGET_PARU="${TARGET_PARU:-1}" \
        TARGET_CACHYOS_PREBUILT_PARU="${TARGET_CACHYOS_PREBUILT_PARU:-1}" \
        TARGET_VMWARE_WORKSTATION="${TARGET_VMWARE_WORKSTATION:-0}" \
        TARGET_GUEST_AGENTS="${TARGET_GUEST_AGENTS:-0}" \
        TARGET_FWUPD="${TARGET_FWUPD:-0}" \
        TARGET_OPENSSH_SERVER="${TARGET_OPENSSH_SERVER:-0}" \
        TARGET_COCKPIT="${TARGET_COCKPIT:-0}" \
        TARGET_REFLECTOR="${TARGET_REFLECTOR:-0}" \
        TARGET_BLUETOOTH="${TARGET_BLUETOOTH:-0}" \
        TARGET_GRML_ZSH="${TARGET_GRML_ZSH:-1}" \
        TARGET_BTRFS_SNAPSHOTS="${TARGET_BTRFS_SNAPSHOTS:-1}" \
        TARGET_SECURITY="${TARGET_SECURITY:-none}" \
        TARGET_TINY_FIRMWARE="${TARGET_TINY_FIRMWARE:-none}" \
        TARGET_ISO_COMP="${TARGET_ISO_COMP:-zstd}" \
        TARGET_LOCALE="${TARGET_LOCALE:-}" \
        TARGET_KEYBOARD_LAYOUT="${TARGET_KEYBOARD_LAYOUT:-}" \
        TARGET_KEYBOARD_VARIANT="${TARGET_KEYBOARD_VARIANT:-}" \
        TARGET_NAME="${TARGET_NAME}" \
        GRUB_LIVEBOOT_LABEL="${GRUB_LIVEBOOT_LABEL:-}" \
        TARGET_INSTALLER="${TARGET_INSTALLER:-calamares}" \
        TARGET_IMAGE_PROFILE="${TARGET_IMAGE_PROFILE:-desktop}" \
        TARGET_NETWORK_STACK="${TARGET_NETWORK_STACK:-network-manager}" \
        TARGET_FIRMWARE="${TARGET_FIRMWARE:-uefi}" \
        /root/build.sh --chroot-internal -

    host_priv rm -f "$WORKSPACE_CHROOT/root/build.sh" "$WORKSPACE_CHROOT/root/install-system" "$WORKSPACE_CHROOT/root/arch-apparmor-migrate"
    host_priv rm -rf "$WORKSPACE_CHROOT/root/lib" "$WORKSPACE_CHROOT/root/calamares-config" "$WORKSPACE_CHROOT/root/hooks"

    unmount_package_cache
    chroot_exit_teardown
}

# ---------------------------------------------------------------------------
# Chroot prepare & finish_up
# ---------------------------------------------------------------------------
function chroot_prepare() {
    echo "=====> running chroot_prepare ..."

    echo "$TARGET_NAME" > /etc/hostname

    configure_tiny_chroot_policies

    pacman-key --init >/dev/null 2>&1 || true
    pacman-key --populate archlinux >/dev/null 2>&1 || true
    if target_needs_obs_jim_repo; then
        obs_jim_setup_target_keyring
    fi
    if target_needs_cachyos_repo; then
        cachyos_setup_target_keyring_and_repo
    fi

    pacman -Sy --noconfirm

    install -d /var/lib/dbus
    systemd-machine-id-setup >/dev/null 2>&1 || true
    if command -v dbus-uuidgen >/dev/null 2>&1; then
        dbus-uuidgen --ensure=/etc/machine-id >/dev/null 2>&1 || true
    fi
    ln -sf /etc/machine-id /var/lib/dbus/machine-id
}

function finish_up() {
    echo "=====> finish_up"

    remove_aur_builder_user
    if command -v gpgconf >/dev/null 2>&1 && [[ -d /etc/pacman.d/gnupg ]]; then
        gpgconf --homedir /etc/pacman.d/gnupg --kill all 2>/dev/null || true
    fi
    rm -f /etc/pacman.d/gnupg/S.gpg-agent* /etc/pacman.d/gnupg/S.dirmngr* 2>/dev/null || true
    rm -f /etc/ssh/ssh_host_*
    printf 'uninitialized\n' > /etc/machine-id
    chmod 0444 /etc/machine-id

    if is_tiny_profile; then
        strip_tiny_rootfs
    fi
    rm -rf /tmp/* /var/tmp/* ~/.bash_history
}

function configure_locale_and_keyboard() {
    local loc="${TARGET_LOCALE:-en_US.UTF-8}"
    echo "=====> Configuring locale: ${loc}"
    if [[ -f /etc/locale.gen ]]; then
        sed -i "s/^# *${loc}/${loc}/" /etc/locale.gen 2>/dev/null || true
    fi
    if [[ ! -f /etc/locale.gen ]] || ! grep -qxF "${loc} UTF-8" /etc/locale.gen; then
        echo "${loc} UTF-8" >> /etc/locale.gen
    fi
    locale-gen
    echo "LANG=${loc}" > /etc/locale.conf

    local kb="${TARGET_KEYBOARD_LAYOUT:-us}"
    local kbv="${TARGET_KEYBOARD_VARIANT:-}"
    echo "=====> Configuring console keymap: ${kb}${kbv:+ ($kbv)}"
    {
        printf 'KEYMAP=%s\n' "$kb"
        printf 'XKBLAYOUT=%s\n' "$kb"
        if [[ -n "$kbv" ]]; then
            printf 'XKBVARIANT=%s\n' "$kbv"
        fi
    } > /etc/vconsole.conf
}

function configure_network_manager_conf() {
    if [[ "${TARGET_NETWORK_STACK:-network-manager}" != "network-manager" ]]; then
        return 0
    fi
    if ! pacman -Qq networkmanager >/dev/null 2>&1; then
        return 0
    fi
    systemctl enable NetworkManager.service >/dev/null 2>&1 || true
    if pacman -Qq systemd-resolvconf >/dev/null 2>&1; then
        systemctl enable systemd-resolved.service >/dev/null 2>&1 || true
    fi
}

# ---------------------------------------------------------------------------
# Archiso Profile Export (--export-profile / --mkarchiso)
# ---------------------------------------------------------------------------
function export_archiso_profile() {
    local prof_dir="${1:-${TARGET_EXPORT_PROFILE:-}}"
    [[ -n "$prof_dir" ]] || return 0

    echo "=====> Exporting standard Arch Wiki archiso profile to: $prof_dir"
    mkdir -p "$prof_dir/airootfs/etc/mkinitcpio.conf.d" "$prof_dir/grub"

    write_clean_mirrorlist "$prof_dir/airootfs/etc/pacman.d/mirrorlist"
    cachyos_write_mirrorlist "$prof_dir/airootfs/etc/pacman.d/cachyos-mirrorlist"
    generate_target_pacman_conf "$prof_dir/pacman.conf" "/etc/pacman.d/mirrorlist" "/etc/pacman.d/cachyos-mirrorlist" 0

    local sfs_opts="('-comp' 'zstd' '-Xcompression-level' '15' '-b' '1M')"
    local img_type="squashfs"
    case "${TARGET_ISO_COMP:-zstd}" in
        xz)    sfs_opts="('-comp' 'xz' '-Xbcj' 'x86' '-b' '1M' '-Xdict-size' '1M')" ;;
        erofs) img_type="erofs"; sfs_opts="('-zlz4hc,12' '-E' 'ztailpacking')" ;;
    esac

    cat <<EOF > "$prof_dir/profiledef.sh"
#!/usr/bin/env bash
# Generated by archiso-builder (--export-profile)
iso_name="$([[ "$AVB_DISTRO" == "cachyos" ]] && echo cachyos || echo archlinux)"
iso_label="$([[ "$AVB_DISTRO" == "cachyos" ]] && echo CACHYOS || echo ARCH)_${ISO_LABEL_DATE}"
iso_publisher="$([[ "$AVB_DISTRO" == "cachyos" ]] && echo 'CachyOS' || echo 'Arch Linux')"
iso_application="Arch Linux Live/Install Medium (${TARGET_IMAGE_PROFILE:-desktop})"
iso_version="${ISO_VERSION_DATE}"
install_dir="arch"
buildmodes=('iso')
bootmodes=('uefi.grub')
pacman_conf="pacman.conf"
airootfs_image_type="${img_type}"
airootfs_image_tool_options=${sfs_opts}
file_permissions=(
  ["/etc/shadow"]="0:0:400"
  ["/root"]="0:0:750"
)
EOF
    chmod 0755 "$prof_dir/profiledef.sh"

    cat <<'EOF' > "$prof_dir/airootfs/etc/mkinitcpio.conf.d/archiso.conf"
HOOKS=(base udev microcode modconf kms archiso archiso_loop_mnt archiso_pxe_common archiso_pxe_nbd archiso_pxe_http archiso_pxe_nfs block filesystems keyboard)
COMPRESSION="zstd"
EOF

    if [[ -d "${WORKSPACE_CHROOT:-}" ]] && pacman -Q --sysroot "$WORKSPACE_CHROOT" >/dev/null 2>&1; then
        pacman -Qq --sysroot "$WORKSPACE_CHROOT" > "$prof_dir/packages.x86_64"
    else
        printf '%s\n' base "$TARGET_KERNEL_PACKAGE" linux-firmware mkinitcpio mkinitcpio-archiso mkinitcpio-nfs-utils nbd pv grub efibootmgr archinstall > "$prof_dir/packages.x86_64"
    fi

    if [[ -n "${WORKSPACE_IMAGE:-}" && -f "${WORKSPACE_IMAGE}/boot/grub/grub.cfg" ]]; then
        cp -f "${WORKSPACE_IMAGE}/boot/grub/grub.cfg" "$prof_dir/grub/grub.cfg"
    else
        cat <<'EOF' > "$prof_dir/grub/grub.cfg"
insmod part_gpt
insmod part_msdos
insmod fat
insmod iso9660
insmod all_video
set default="0"
set timeout=15

menuentry "Arch Linux (%ARCH%)" {
    set gfxpayload=keep
    linux /%INSTALL_DIR%/boot/%ARCH%/vmlinuz-%KERNEL% archisobasedir=%INSTALL_DIR% archisosearchuuid=%ARCHISO_UUID% cow_spacesize=4G quiet
    initrd /%INSTALL_DIR%/boot/%ARCH%/initramfs-%KERNEL%.img
}
EOF
        sed -i "s|%KERNEL%|${TARGET_KERNEL_PACKAGE:-linux}|g" "$prof_dir/grub/grub.cfg"
    fi
    if [[ -n "${WORKSPACE_IMAGE:-}" && -f "${WORKSPACE_IMAGE}/boot/grub/loopback.cfg" ]]; then
        cp -f "${WORKSPACE_IMAGE}/boot/grub/loopback.cfg" "$prof_dir/grub/loopback.cfg"
    fi
    ui_ok "Exported archiso profile: ${prof_dir}"
}

# ---------------------------------------------------------------------------
# Interactive & non-interactive option resolution
# ---------------------------------------------------------------------------
function interactive_mode_pick() {
    if [[ ! -t 0 ]]; then
        return 0
    fi

    local cfg_name
    cfg_name="$(default_config_filename)"
    ui_heading "Build mode"
    _ui_c_out '1;32'; printf '  %s 1) ' "$UI_SYM_PTR"; _ui_r_out
    printf '%-10s %s ' "Basic" "Guided build with sensible defaults (popular DEs & automatic DM)"
    _ui_c_out '32'; printf '[default]\n'; _ui_r_out
    printf '               %s\n' "(workspace in /var/cache/archiso-builder, artifact saved to ~)"
    printf '    2) %-10s %s\n' "Advanced" "Categorized DE/WM/AUR/Custom menus, DM picker, config (${cfg_name}),"
    printf '               %s\n' "workspace reuse, --export-profile, custom paths, --no-interactive"

    local choice
    while true; do
        read -r -p "  Mode [1/2, Enter=1]: " choice
        case "${choice,,}" in
            ""|1|b|basic)     export ADVANCED_MODE=0; break ;;
            2|a|adv|advanced) export ADVANCED_MODE=1; break ;;
            *) ui_warn "Invalid selection '$choice' -- enter 1 (basic) or 2 (advanced)." ;;
        esac
    done
    ui_ok "Build mode: $([[ "$ADVANCED_MODE" -eq 1 ]] && echo "advanced" || echo "basic")"
}

function resolve_release_choice() {
    export TARGET_ARCH_RELEASE="rolling"
}

function resolve_arch_choice() {
    if [[ -n "${TARGET_ARCH:-}" ]]; then
        normalize_arch_variant
        return 0
    fi
    export TARGET_ARCH="x86_64"
}

function resolve_profile_choice() {
    if [[ -z "${TARGET_IMAGE_PROFILE:-}" ]]; then
        if prompts_enabled; then
            ui_menu "Build profile" "Select system edition / profile:" "desktop" \
                "desktop" "Full graphical desktop (Firefox + Helium, paru, Calamares + CLI)" \
                "gaming"  "Gaming / SteamOS Deck Mode (Gamescope Big Picture + Desktop switch)" \
                "cli"     "Full CLI / TTY-only (grml-zsh, archinstall + install-system)" \
                "tiny"    "Tiny Core-style CLI (ultra-stripped, RAM copytoram, tce-load + filetool)"
            export TARGET_IMAGE_PROFILE="$UI_REPLY"
        else
            export TARGET_IMAGE_PROFILE="desktop"
        fi
    fi
    export TARGET_IMAGE_PROFILE="${TARGET_IMAGE_PROFILE,,}"
    case "$TARGET_IMAGE_PROFILE" in
        tiny-cli|tinycore|core) export TARGET_IMAGE_PROFILE="tiny" ;;
        steamos|deck|gamer)     export TARGET_IMAGE_PROFILE="gaming" ;;
    esac

    if is_cli_like_profile; then
        if [[ -n "${TARGET_DESKTOP:-}" && "${TARGET_DESKTOP,,}" != "cli" && "${TARGET_DESKTOP,,}" != "tiny" ]]; then
            ui_warn "${TARGET_IMAGE_PROFILE^^} profile selected -- ignoring desktop '${TARGET_DESKTOP}'."
        fi
        export TARGET_DESKTOP="cli"
        if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
            export TARGET_INSTALLER="cli"
        fi
    fi
}

function resolve_network_stack_choice() {
    if [[ -n "${TARGET_NETWORK_STACK:-}" ]]; then
        case "${TARGET_NETWORK_STACK,,}" in
            networkd|systemd-networkd)        export TARGET_NETWORK_STACK="networkd" ;;
            nm|networkmanager|network-manager) export TARGET_NETWORK_STACK="network-manager" ;;
            *)
                ui_err "TARGET_NETWORK_STACK must be networkd or network-manager (got: '${TARGET_NETWORK_STACK}')."
                exit 1
                ;;
        esac
    fi

    if ! is_cli_like_profile; then
        export TARGET_NETWORK_STACK="network-manager"
        return 0
    fi

    if [[ -n "${TARGET_NETWORK_STACK:-}" ]]; then
        return 0
    fi

    if prompts_enabled; then
        ui_menu "Network stack (${TARGET_IMAGE_PROFILE} profile)" "Choose network manager:" "networkd" \
            "networkd"        "systemd-networkd + systemd-resolved + iwd (lean, Arch ISO style)" \
            "network-manager" "NetworkManager (nmcli / nmtui)"
        export TARGET_NETWORK_STACK="$UI_REPLY"
        ui_ok "TARGET_NETWORK_STACK=$TARGET_NETWORK_STACK"
        return 0
    fi
    export TARGET_NETWORK_STACK="networkd"
}

function resolve_kernel_choice() {
    if [[ -n "${TARGET_KERNEL_FLAVOR:-}" ]]; then
        return 0
    fi

    if ! prompts_enabled; then
        if [[ "$AVB_DISTRO" == "cachyos" ]]; then
            local def_ck="cachyos"
            is_gaming_profile && def_ck="cachyos-deckify"
            export TARGET_KERNEL_FLAVOR="$def_ck"
        else
            export TARGET_KERNEL_FLAVOR="linux"
        fi
        return 0
    fi

    if [[ "$AVB_DISTRO" == "cachyos" ]]; then
        local def_ck="cachyos"
        is_gaming_profile && def_ck="cachyos-deckify"
        ui_menu "Kernel flavor (CachyOS)" "Select CachyOS or Arch kernel:" "$def_ck" \
            "cachyos"         "linux-cachyos (default CachyOS BORE + LTO kernel)" \
            "cachyos-lts"     "linux-cachyos-lts (long-term support CachyOS kernel)" \
            "cachyos-bore"    "linux-cachyos-bore (BORE scheduler tuned)" \
            "cachyos-bmq"     "linux-cachyos-bmq (BitMap Queue scheduler)" \
            "cachyos-deckify" "linux-cachyos-deckify (handheld / SteamOS Deck patches)" \
            "linux"           "Vanilla Arch mainline kernel" \
            "lts"             "Vanilla Arch linux-lts kernel"
    else
        ui_menu "Kernel flavor (Vanilla Arch)" "Select Arch kernel (CachyOS kernels auto-add [cachyos] below [extra]):" "linux" \
            "linux"           "Vanilla Arch mainline kernel (recommended)" \
            "lts"             "Vanilla Arch linux-lts (long-term stability)" \
            "zen"             "Vanilla Arch linux-zen (desktop/gaming optimized)" \
            "hardened"        "Vanilla Arch linux-hardened (security focused)" \
            "cachyos"         "Optional CachyOS kernel (linux-cachyos; keeps Arch base)" \
            "cachyos-lts"     "Optional CachyOS LTS kernel (linux-cachyos-lts)" \
            "cachyos-deckify" "Optional CachyOS Deckify kernel (handheld / SteamOS)"
    fi
    export TARGET_KERNEL_FLAVOR="$UI_REPLY"
    ui_ok "TARGET_KERNEL_FLAVOR=$TARGET_KERNEL_FLAVOR"
}

function resolve_desktop_choice() {
    if [[ -n "${TARGET_DESKTOP:-}" ]]; then
        return 0
    fi

    if ! prompts_enabled; then
        export TARGET_DESKTOP="kde-plasma"
        return 0
    fi

    if [[ "${ADVANCED_MODE:-0}" != "1" ]]; then
        # Beginner / Basic mode: flat popular list with automatic Display Manager
        local prompt="Choose a desktop environment or window manager (auto Display Manager):"
        is_gaming_profile && prompt="Choose the fallback Desktop Mode behind Gamescope Deck UI:"
        ui_menu "Desktop environment" "$prompt" "kde-plasma" \
            "kde-plasma" "KDE Plasma (Wayland + SDDM Breeze)" \
            "gnome"      "GNOME (Wayland + GDM)" \
            "cosmic"     "COSMIC Desktop (Rust Wayland + cosmic-greeter)" \
            "xfce"       "XFCE 4 + Goodies (LightDM)" \
            "cinnamon"   "Cinnamon Desktop (LightDM)" \
            "budgie"     "Budgie Desktop (LightDM)" \
            "mate"       "MATE Desktop (LightDM)" \
            "lxqt"       "LXQt Lightweight Qt (SDDM)" \
            "lxde"       "LXDE Classic Lightweight (LightDM)" \
            "hyprland"   "Hyprland Dynamic Wayland Tiling (SDDM)" \
            "sway"       "Sway i3-compatible Wayland (greetd)" \
            "niri"       "Niri Scrollable Wayland Tiling (SDDM)" \
            "i3"         "i3-wm X11 Tiling (LightDM)" \
            "openbox"    "Openbox Lightweight X11 (LightDM)"
        export TARGET_DESKTOP="$UI_REPLY"
        ui_ok "TARGET_DESKTOP=$TARGET_DESKTOP"
        return 0
    fi

    # Advanced mode: categorized menu (Official DEs, Official WMs, AUR DEs/WMs, Custom)
    while true; do
        ui_menu "Desktop / WM Category (Advanced)" "Choose a desktop or window manager category:" "official-de" \
            "official-de" "Official Arch Desktop Environments (KDE, GNOME, COSMIC, XFCE, Deepin...)" \
            "official-wm" "Official Wayland Compositors & X11 WMs (Hyprland, Sway, Niri, i3, bspwm...)" \
            "aur-de-wm"   "Unofficial AUR DEs & WMs via paru (Cutefish, Lumina, CDE, SwayFX, dwm...)" \
            "custom"      "Custom package list (enter space-separated Arch packages)"
        case "$UI_REPLY" in
            official-de)
                ui_menu "Official Arch Desktops" "Select Desktop Environment:" "kde-plasma" \
                    "kde-plasma"      "KDE Plasma (minimal/standard/full tiers)" \
                    "gnome"           "GNOME Desktop" \
                    "gnome-flashback" "GNOME Flashback (GNOME 2 layout)" \
                    "cosmic"          "COSMIC Desktop (System76 Rust DE)" \
                    "xfce"            "XFCE 4 + Goodies" \
                    "cinnamon"        "Cinnamon Desktop" \
                    "budgie"          "Budgie Desktop" \
                    "mate"            "MATE Desktop" \
                    "lxqt"            "LXQt Desktop" \
                    "lxde"            "LXDE Desktop" \
                    "deepin"          "Deepin Desktop Environment" \
                    "pantheon"        "Pantheon (elementary)" \
                    "enlightenment"   "Enlightenment" \
                    "ukui"            "UKUI Desktop" \
                    "phosh"           "Phosh Mobile Shell (Wayland)" \
                    "sugar"           "Sugar Learning Platform"
                export TARGET_DESKTOP="$UI_REPLY"
                break
                ;;
            official-wm)
                ui_menu "Official Wayland & X11 WMs" "Select Compositor or Window Manager:" "hyprland" \
                    "hyprland"     "Wayland: Hyprland (dynamic tiling)" \
                    "sway"         "Wayland: Sway (i3-compatible wlroots)" \
                    "niri"         "Wayland: Niri (scrollable tiling)" \
                    "river"        "Wayland: River (dynamic tiling)" \
                    "wayfire"      "Wayland: Wayfire (3D Compiz-like)" \
                    "labwc"        "Wayland: labwc (Openbox-inspired)" \
                    "weston"       "Wayland: Weston reference compositor" \
                    "cage"         "Wayland: Cage kiosk compositor" \
                    "mangowm"      "Wayland: MangoWM (dwl-based)" \
                    "i3"           "X11: i3-wm" \
                    "bspwm"        "X11: bspwm + sxhkd" \
                    "awesome"      "X11: awesome (Lua dynamic)" \
                    "qtile"        "X11/Wayland: Qtile (Python)" \
                    "openbox"      "X11: Openbox" \
                    "fluxbox"      "X11: Fluxbox" \
                    "icewm"        "X11: IceWM" \
                    "jwm"          "X11: JWM" \
                    "windowmaker"  "X11: Window Maker" \
                    "fvwm3"        "X11: FVWM3" \
                    "herbstluftwm" "X11: herbstluftwm" \
                    "xmonad"       "X11: XMonad (Haskell)"
                export TARGET_DESKTOP="$UI_REPLY"
                break
                ;;
            aur-de-wm)
                ui_menu "Unofficial AUR DEs & WMs (paru)" "Select AUR desktop/WM (built via paru):" "swayfx" \
                    "swayfx"        "AUR Wayland: SwayFX" \
                    "dwl"           "AUR Wayland: dwl" \
                    "miracle-wm"    "AUR Wayland: miracle-wm" \
                    "pinnacle-comp" "AUR Wayland: pinnacle-comp" \
                    "dwm"           "AUR X11: dwm" \
                    "leftwm"        "AUR X11: LeftWM" \
                    "spectrwm"      "AUR X11: spectrwm" \
                    "berry"         "AUR X11: berry" \
                    "cwm"           "AUR X11: cwm" \
                    "afterstep"     "AUR X11: AfterStep" \
                    "windowlab"     "AUR X11: WindowLab" \
                    "cutefish"      "AUR DE: Cutefish" \
                    "lumina"        "AUR DE: Lumina" \
                    "cde"           "AUR DE: CDE (Common Desktop Environment)" \
                    "sonicde"       "AUR DE: SonicDE" \
                    "paperde"       "AUR DE: PaperDE" \
                    "thedesk"       "AUR DE: theDesk" \
                    "orbitiny"      "AUR DE: Orbitiny"
                export TARGET_DESKTOP="$UI_REPLY"
                break
                ;;
            custom)
                export TARGET_DESKTOP="custom"
                ui_input "Custom Desktop Packages" "Space-separated packages to install" "xorg-server xfce4 lightdm lightdm-gtk-greeter"
                export TARGET_CUSTOM_DESKTOP_PKGS="$UI_REPLY"
                break
                ;;
        esac
    done
    ui_ok "TARGET_DESKTOP=$TARGET_DESKTOP"
}

function resolve_display_manager_choice() {
    if is_cli_like_profile; then
        export TARGET_DISPLAY_MANAGER="none"
        return 0
    fi
    if [[ -n "${TARGET_DISPLAY_MANAGER:-}" ]]; then
        export TARGET_DISPLAY_MANAGER="${TARGET_DISPLAY_MANAGER,,}"
        return 0
    fi
    if [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled; then
        local auto_dm
        auto_dm="$(resolve_default_dm_for_desktop "${TARGET_DESKTOP:-kde-plasma}")"
        ui_menu "Display Manager (Advanced)" "Select login/display manager (recommended: ${auto_dm}):" "auto" \
            "auto"                 "Automatic best fit for ${TARGET_DESKTOP:-kde-plasma} (${auto_dm})" \
            "sddm"                 "SDDM (Qt/QML, Wayland + X11)" \
            "gdm"                  "GDM (GNOME Display Manager)" \
            "lightdm"              "LightDM + GTK Greeter" \
            "cosmic-greeter"       "COSMIC Greeter" \
            "plasma-login-manager" "KDE Plasma Login Manager" \
            "greetd"               "greetd + tuigreet (TUI/Wayland)" \
            "ly"                   "Ly (lightweight Zig TUI DM)" \
            "lemurs"               "Lemurs (Rust TUI DM)" \
            "emptty"               "Emptty (Go CLI DM)" \
            "lxdm"                 "LXDM (lightweight X11)" \
            "none"                 "None (startx / TTY login)"
        export TARGET_DISPLAY_MANAGER="$UI_REPLY"
        ui_ok "TARGET_DISPLAY_MANAGER=$TARGET_DISPLAY_MANAGER"
        return 0
    fi
    export TARGET_DISPLAY_MANAGER="auto"
}

function resolve_desktop_suboptions() {
    if [[ "${TARGET_DESKTOP:-kde-plasma}" == "kde-plasma" ]]; then
        if [[ -z "${TARGET_KDE_TIER:-}" ]]; then
            if prompts_enabled; then
                ui_menu "KDE Plasma Tier" "Select KDE package tier:" "standard" \
                    "standard" "plasma-meta + Konsole, Dolphin, Kate, Discover (recommended)" \
                    "minimal"  "plasma-desktop + Konsole, Dolphin (lightweight)" \
                    "full"     "plasma-meta + kde-applications-meta (complete KDE suite)"
                export TARGET_KDE_TIER="$UI_REPLY"
            else
                export TARGET_KDE_TIER="standard"
            fi
        fi
    else
        export TARGET_KDE_TIER="${TARGET_KDE_TIER:-standard}"
    fi

    if [[ "${TARGET_DESKTOP:-}" == "gnome" && -z "${TARGET_GNOME_EXTRAS+x}" ]]; then
        if prompts_enabled && ui_confirm "Install extra GNOME apps (gnome-extra)?" n; then
            export TARGET_GNOME_EXTRAS=1
        else
            export TARGET_GNOME_EXTRAS=0
        fi
    fi
    export TARGET_GNOME_EXTRAS="${TARGET_GNOME_EXTRAS:-0}"

    if [[ "${TARGET_DESKTOP:-}" == "mate" && -z "${TARGET_MATE_EXTRAS+x}" ]]; then
        if prompts_enabled && ui_confirm "Install extra MATE apps (mate-extra)?" n; then
            export TARGET_MATE_EXTRAS=1
        else
            export TARGET_MATE_EXTRAS=0
        fi
    fi
    export TARGET_MATE_EXTRAS="${TARGET_MATE_EXTRAS:-0}"
}

function interactive_toggle_pick() {
    local var_name="$1" heading="$2" install_label="$3" _skip_label="$4" _prompt_label="$5" default="${6:-n}"
    if ! prompts_enabled; then
        ui_err "No terminal is available. Set ${var_name}=0|1."
        exit 1
    fi
    if ui_confirm "${heading}: ${install_label}?" "$default"; then
        export "$var_name"="1"
    else
        export "$var_name"="0"
    fi
    ui_ok "${var_name}=${!var_name}"
}

function resolve_browser_selection() {
    if is_cli_like_profile; then
        export TARGET_FIREFOX=0 TARGET_HELIUM=0 TARGET_BRAVE_CHANNEL="none"
        export TARGET_LIBREWOLF=0 TARGET_CHROMIUM=0 TARGET_VIVALDI=0 TARGET_THUNDERBIRD=0
        return 0
    fi

    if [[ -z "${TARGET_FIREFOX+x}" ]]; then
        if prompts_enabled; then
            interactive_toggle_pick TARGET_FIREFOX "Firefox" "Pre-install Firefox (official Arch [extra])" "Skip" "Firefox" y
        else
            export TARGET_FIREFOX=1
        fi
    fi

    if [[ -z "${TARGET_HELIUM+x}" ]]; then
        if prompts_enabled; then
            interactive_toggle_pick TARGET_HELIUM "Helium Browser" "Pre-install Helium (helium-browser-bin)" "Skip" "Helium" y
        else
            export TARGET_HELIUM=1
        fi
    fi

    if [[ -z "${TARGET_BRAVE_CHANNEL:-}" ]]; then
        if [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled; then
            ui_menu "Brave Browser (AUR)" "Choose Brave channel:" "none" \
                "none"    "Skip Brave" \
                "release" "Brave Stable (brave-bin)" \
                "origin"  "Brave Nightly (brave-nightly-bin)"
            export TARGET_BRAVE_CHANNEL="$UI_REPLY"
        else
            export TARGET_BRAVE_CHANNEL="none"
        fi
    fi

    if [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled; then
        if [[ -z "${TARGET_LIBREWOLF+x}" ]]; then interactive_toggle_pick TARGET_LIBREWOLF "LibreWolf" "Pre-install librewolf-bin (AUR)" "Skip" "LibreWolf" n; fi
        if [[ -z "${TARGET_CHROMIUM+x}" ]]; then interactive_toggle_pick TARGET_CHROMIUM "Chromium" "Pre-install chromium" "Skip" "Chromium" n; fi
        if [[ -z "${TARGET_VIVALDI+x}" ]]; then interactive_toggle_pick TARGET_VIVALDI "Vivaldi" "Pre-install vivaldi" "Skip" "Vivaldi" n; fi
        if [[ -z "${TARGET_THUNDERBIRD+x}" ]]; then interactive_toggle_pick TARGET_THUNDERBIRD "Thunderbird" "Pre-install thunderbird" "Skip" "Thunderbird" n; fi
    fi

    export TARGET_FIREFOX="${TARGET_FIREFOX:-1}"
    export TARGET_HELIUM="${TARGET_HELIUM:-1}"
    export TARGET_BRAVE_CHANNEL="${TARGET_BRAVE_CHANNEL:-none}"
    export TARGET_LIBREWOLF="${TARGET_LIBREWOLF:-0}"
    export TARGET_CHROMIUM="${TARGET_CHROMIUM:-0}"
    export TARGET_VIVALDI="${TARGET_VIVALDI:-0}"
    export TARGET_THUNDERBIRD="${TARGET_THUNDERBIRD:-0}"
}

function resolve_gpu_and_extras_choices() {
    if ! is_cli_like_profile && [[ -z "${TARGET_GPU_NVIDIA:-}" ]]; then
        if prompts_enabled; then
            ui_menu "GPU Drivers" "Mesa (AMD RADV + Intel ANV + Nouveau NVK) is always included. Add NVIDIA?" "none" \
                "none"        "Open-source Mesa only (AMD / Intel / Nouveau NVK)" \
                "open"        "NVIDIA Open Kernel Modules (nvidia-open-dkms, Turing+)" \
                "proprietary" "NVIDIA Proprietary DKMS (nvidia-dkms)" \
                "legacy"      "NVIDIA Legacy 470xx (AUR nvidia-470xx-dkms, Kepler)"
            export TARGET_GPU_NVIDIA="$UI_REPLY"
        else
            export TARGET_GPU_NVIDIA="none"
        fi
    fi
    export TARGET_GPU_NVIDIA="${TARGET_GPU_NVIDIA:-none}"

    if is_tiny_profile; then
        if [[ -z "${TARGET_TINY_FIRMWARE:-}" ]]; then
            if prompts_enabled; then
                ui_menu "Tiny CLI Firmware" "Choose firmware inclusion for --profile=tiny:" "none" \
                    "none" "Ultra-minimal (~250 MB): skip linux-firmware (install later with 'tce-load --firmware')" \
                    "full" "Hardware-ready (~550 MB): include linux-firmware for Wi-Fi/bare-metal"
                export TARGET_TINY_FIRMWARE="$UI_REPLY"
            else
                export TARGET_TINY_FIRMWARE="none"
            fi
        fi
        export TARGET_PARU="${TARGET_PARU:-0}"
    else
        export TARGET_TINY_FIRMWARE="${TARGET_TINY_FIRMWARE:-full}"
        if [[ -z "${TARGET_PARU+x}" ]]; then
            if prompts_enabled; then
                interactive_toggle_pick TARGET_PARU "AUR Helper (paru)" "Pre-install paru AUR helper" "Skip" "paru" y
            else
                export TARGET_PARU=1
            fi
        fi
    fi

    if [[ -z "${TARGET_VMWARE_WORKSTATION+x}" ]] && ! is_cli_like_profile; then
        if prompts_enabled; then
            interactive_toggle_pick TARGET_VMWARE_WORKSTATION "VMware Workstation (OBS repo)" \
                "Pre-install vmware-workstation-jim from OBS repo" "Skip" "VMware" n
        else
            export TARGET_VMWARE_WORKSTATION=0
        fi
    fi
    export TARGET_VMWARE_WORKSTATION="${TARGET_VMWARE_WORKSTATION:-0}"

    if [[ -z "${TARGET_GUEST_AGENTS+x}" ]] && ! is_tiny_profile; then
        if prompts_enabled; then
            interactive_toggle_pick TARGET_GUEST_AGENTS "VM Guest Agents" \
                "Pre-install qemu-guest-agent, open-vm-tools, spice-vdagent" "Skip" "Guest Agents" n
        else
            export TARGET_GUEST_AGENTS=0
        fi
    fi
    export TARGET_GUEST_AGENTS="${TARGET_GUEST_AGENTS:-0}"

    if [[ -z "${TARGET_SECURITY:-}" ]]; then
        if [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled && ! is_tiny_profile; then
            ui_menu "Security LSM" "Select Linux Security Module configuration:" "none" \
                "none"     "Standard Vanilla Arch (no AppArmor LSM; arch-apparmor-migrate included)" \
                "apparmor" "Enable AppArmor LSM (apparmor + GRUB lsm=apparmor parameters)"
            export TARGET_SECURITY="$UI_REPLY"
        else
            export TARGET_SECURITY="none"
        fi
    fi

    if [[ -z "${TARGET_BTRFS_SNAPSHOTS+x}" ]] && ! is_tiny_profile; then
        export TARGET_BTRFS_SNAPSHOTS=1
    fi
    export TARGET_BTRFS_SNAPSHOTS="${TARGET_BTRFS_SNAPSHOTS:-0}"

    if [[ -z "${TARGET_OPENSSH_SERVER+x}" ]]; then
        if prompts_enabled; then
            interactive_toggle_pick TARGET_OPENSSH_SERVER "OpenSSH Server" "Pre-install & enable sshd" "Skip" "OpenSSH" n
        else
            export TARGET_OPENSSH_SERVER=0
        fi
    fi
    if [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled && ! is_tiny_profile; then
        if [[ -z "${TARGET_FWUPD+x}" ]]; then interactive_toggle_pick TARGET_FWUPD "fwupd" "Pre-install fwupd" "Skip" "fwupd" n; fi
        if [[ -z "${TARGET_COCKPIT+x}" ]]; then interactive_toggle_pick TARGET_COCKPIT "Cockpit" "Pre-install Cockpit web console" "Skip" "Cockpit" n; fi
        if [[ -z "${TARGET_REFLECTOR+x}" ]]; then interactive_toggle_pick TARGET_REFLECTOR "Reflector" "Pre-install reflector mirror ranker" "Skip" "Reflector" n; fi
        if [[ -z "${TARGET_BLUETOOTH+x}" ]]; then interactive_toggle_pick TARGET_BLUETOOTH "Bluetooth" "Pre-install bluez + bluez-utils" "Skip" "Bluetooth" n; fi
    fi

    if [[ "$AVB_OUTPUT_KIND" == "iso" && -z "${TARGET_ISO_COMP:-}" ]]; then
        if is_tiny_profile; then
            export TARGET_ISO_COMP="xz"
        elif [[ "${ADVANCED_MODE:-0}" == "1" ]] && prompts_enabled; then
            ui_menu "ISO Compression" "Select SquashFS/EROFS compression:" "zstd" \
                "zstd"  "zstd (fast build & fast boot — recommended for 2-core CPUs)" \
                "xz"    "xz -9e (smallest ISO size; slower build)" \
                "erofs" "EROFS (modern read-only filesystem)"
            export TARGET_ISO_COMP="$UI_REPLY"
        else
            export TARGET_ISO_COMP="zstd"
        fi
    fi

    export TARGET_PARU="${TARGET_PARU:-1}"
    export TARGET_FWUPD="${TARGET_FWUPD:-0}"
    export TARGET_OPENSSH_SERVER="${TARGET_OPENSSH_SERVER:-0}"
    export TARGET_COCKPIT="${TARGET_COCKPIT:-0}"
    export TARGET_REFLECTOR="${TARGET_REFLECTOR:-0}"
    export TARGET_BLUETOOTH="${TARGET_BLUETOOTH:-0}"
    export TARGET_SECURITY="${TARGET_SECURITY:-none}"
    export TARGET_ISO_COMP="${TARGET_ISO_COMP:-zstd}"
}

function check_common_settings() {
    assert_supported_release || exit 1
    normalize_arch_variant
    normalize_desktop_variant

    if [[ ! "${TARGET_ARCH_MIRROR:-}" =~ ^https?://[^[:space:]]+$ ]]; then
        ui_err "TARGET_ARCH_MIRROR must be a valid http:// or https:// URL (got: '${TARGET_ARCH_MIRROR:-}')."
        exit 1
    fi

    case "${TARGET_IMAGE_PROFILE:-desktop}" in
        desktop|gaming|cli|tiny) ;;
        *)
            ui_err "TARGET_IMAGE_PROFILE must be desktop, gaming, cli, or tiny (got: '${TARGET_IMAGE_PROFILE:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_NETWORK_STACK:-network-manager}" in
        networkd|network-manager) ;;
        *)
            ui_err "TARGET_NETWORK_STACK must be networkd or network-manager (got: '${TARGET_NETWORK_STACK:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_KDE_TIER:-standard}" in
        minimal|standard|full) ;;
        *)
            ui_err "TARGET_KDE_TIER must be minimal, standard, or full (got: '${TARGET_KDE_TIER:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_GPU_NVIDIA:-none}" in
        none|open|proprietary|legacy) ;;
        *)
            ui_err "TARGET_GPU_NVIDIA must be none, open, proprietary, or legacy (got: '${TARGET_GPU_NVIDIA:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_BRAVE_CHANNEL:-none}" in
        none|release|origin) ;;
        *)
            ui_err "TARGET_BRAVE_CHANNEL must be none, release, or origin (got: '${TARGET_BRAVE_CHANNEL:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_SECURITY:-none}" in
        none|apparmor) ;;
        *)
            ui_err "TARGET_SECURITY must be none or apparmor (got: '${TARGET_SECURITY:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_TINY_FIRMWARE:-none}" in
        none|full) ;;
        *)
            ui_err "TARGET_TINY_FIRMWARE must be none or full (got: '${TARGET_TINY_FIRMWARE:-}')."
            exit 1
            ;;
    esac
    case "${TARGET_ISO_COMP:-zstd}" in
        zstd|xz|erofs) ;;
        *)
            ui_err "TARGET_ISO_COMP must be zstd, xz, or erofs (got: '${TARGET_ISO_COMP:-}')."
            exit 1
            ;;
    esac

    assert_bool_var TARGET_MULTILIB 1
    assert_bool_var TARGET_CACHYOS_REPO
    assert_bool_var TARGET_OBS_JIM_REPO
    assert_bool_var TARGET_CACHYOS_SETTINGS
    assert_bool_var TARGET_SCX_SCHEDS
    assert_bool_var TARGET_GNOME_EXTRAS
    assert_bool_var TARGET_MATE_EXTRAS
    assert_bool_var TARGET_FIREFOX 1
    assert_bool_var TARGET_HELIUM 1
    assert_bool_var TARGET_LIBREWOLF
    assert_bool_var TARGET_CHROMIUM
    assert_bool_var TARGET_VIVALDI
    assert_bool_var TARGET_THUNDERBIRD
    assert_bool_var TARGET_PARU 1
    assert_bool_var TARGET_CACHYOS_PREBUILT_PARU 1
    assert_bool_var TARGET_VMWARE_WORKSTATION
    assert_bool_var TARGET_GUEST_AGENTS
    assert_bool_var TARGET_FWUPD
    assert_bool_var TARGET_OPENSSH_SERVER
    assert_bool_var TARGET_COCKPIT
    assert_bool_var TARGET_REFLECTOR
    assert_bool_var TARGET_BLUETOOTH
    assert_bool_var TARGET_GRML_ZSH 1
    assert_bool_var TARGET_BTRFS_SNAPSHOTS 1
}

# ---------------------------------------------------------------------------
# Config loader & wizard (Advanced mode)
# ---------------------------------------------------------------------------
function _trim_ws() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

function load_config_file() {
    local config_path="$1"
    if [[ ! -f "$config_path" ]]; then
        ui_err "Config file not found: $config_path"
        exit 1
    fi
    ui_info "Loading config from: $config_path"
    local line key val
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        line="${line%%[[:space:]]\#*}"
        if [[ "$line" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            val="$(_trim_ws "${BASH_REMATCH[2]}")"
            if [[ "$val" == \"*\" && "$val" == *\" ]] || [[ "$val" == \'*\' && "$val" == *\' ]]; then
                val="${val:1:${#val}-2}"
                val="$(_trim_ws "$val")"
            fi
            case "$key" in
                TARGET_ARCH_RELEASE|TARGET_ARCH|TARGET_ARCH_MIRROR|TARGET_MULTILIB|\
                TARGET_CACHYOS_REPO|TARGET_OBS_JIM_REPO|TARGET_CACHYOS_SETTINGS|TARGET_SCX_SCHEDS|\
                TARGET_KERNEL_FLAVOR|TARGET_KERNEL_PACKAGE|TARGET_IMAGE_PROFILE|\
                TARGET_DESKTOP|TARGET_CUSTOM_DESKTOP_PKGS|TARGET_DISPLAY_MANAGER|\
                TARGET_KDE_TIER|TARGET_GNOME_EXTRAS|TARGET_MATE_EXTRAS|TARGET_GPU_NVIDIA|\
                TARGET_FIREFOX|TARGET_HELIUM|TARGET_BRAVE_CHANNEL|TARGET_LIBREWOLF|\
                TARGET_CHROMIUM|TARGET_VIVALDI|TARGET_THUNDERBIRD|\
                TARGET_PARU|TARGET_CACHYOS_PREBUILT_PARU|TARGET_VMWARE_WORKSTATION|\
                TARGET_GUEST_AGENTS|TARGET_FWUPD|TARGET_OPENSSH_SERVER|TARGET_COCKPIT|\
                TARGET_REFLECTOR|TARGET_BLUETOOTH|TARGET_GRML_ZSH|TARGET_BTRFS_SNAPSHOTS|\
                TARGET_SECURITY|TARGET_TINY_FIRMWARE|TARGET_ISO_COMP|TARGET_INSTALLER|\
                TARGET_NETWORK_STACK|TARGET_ROOT_FS|TARGET_FIRMWARE|TARGET_DISK_SIZE_GB|\
                TARGET_IMG_ALLOC|TARGET_USER_MODE|TARGET_USERNAME|TARGET_USER_PASSWORD|\
                TARGET_USER_FULLNAME|TARGET_HOSTNAME|TARGET_SHELL|TARGET_VM_FORMATS|\
                TARGET_LOCALE|TARGET_KEYBOARD_LAYOUT|TARGET_KEYBOARD_VARIANT|\
                TARGET_NAME|TARGET_EXPORT_PROFILE|GRUB_LIVEBOOT_LABEL|\
                ARCHISO_BUILDER_WORKSPACE|AVB_WORKSPACE|AVB_OUTPUT_DIR|AVB_UI_MODE|\
                NO_CONFIRM|INTERACTIVE|ADVANCED_MODE|HOOKS_DIR)
                    if [[ -n "$val" ]]; then export "$key=$val"; fi
                    ;;
                *)
                    ui_warn "Config: ignoring unknown key '$key'"
                    ;;
            esac
        fi
    done < "$config_path"
}

function generate_config_wizard() {
    if ! prompts_enabled; then
        ui_err "Config wizard requires an interactive terminal."
        exit 1
    fi

    local cfg_file
    cfg_file="$(default_config_filename)"
    local out_path="${CLI_CONFIG_PATH:-$SCRIPT_DIR/$cfg_file}"

    ui_banner "Build Configuration Wizard (${cfg_file})"
    echo "  Press Enter to accept the [default] value shown in brackets."
    echo

    if [[ -f "$out_path" ]]; then
        if ! ui_confirm "$out_path already exists. Overwrite?" n; then
            ui_info "Wizard cancelled."
            exit 0
        fi
    fi

    local _profile _kernel _desktop _dm _kde_tier _nvidia _network _comp
    local _firefox _helium _paru _vmware _security _tiny_fw _btrfs_snap
    local _firmware _alloc _disk_size _user_mode _vm_formats _root_fs _mirror
    local _locale _kb _ui_mode _name

    ui_input "Profile" "Build profile (desktop / gaming / cli / tiny)" "desktop"
    _profile="${UI_REPLY,,}"
    local _def_kern="linux"
    [[ "$AVB_DISTRO" == "cachyos" ]] && _def_kern="$([[ "$_profile" == "gaming" ]] && echo cachyos-deckify || echo cachyos)"
    ui_input "Kernel" "Kernel flavor (linux / lts / zen / hardened / cachyos / cachyos-lts / cachyos-deckify)" "$_def_kern"
    _kernel="${UI_REPLY,,}"

    _desktop="cli" _dm="none" _kde_tier="standard" _nvidia="none" _firefox="0" _helium="0" _vmware="0"
    if [[ "$_profile" == "desktop" || "$_profile" == "gaming" ]]; then
        ui_input "Desktop" "Desktop / WM slug (kde-plasma, gnome, cosmic, xfce, hyprland, sway, niri, i3...)" "kde-plasma"
        _desktop="${UI_REPLY,,}"
        ui_input "Display Manager" "Display manager (auto / sddm / gdm / lightdm / ly / greetd)" "auto"
        _dm="${UI_REPLY,,}"
        if [[ "$_desktop" == "kde-plasma" ]]; then
            ui_input "KDE tier" "KDE tier (minimal / standard / full)" "standard"
            _kde_tier="${UI_REPLY,,}"
        fi
        ui_input "NVIDIA" "NVIDIA driver (none / open / proprietary / legacy)" "none"
        _nvidia="${UI_REPLY,,}"
        ui_input "Firefox" "Pre-install Firefox? (0/1)" "1"
        _firefox="$UI_REPLY"
        ui_input "Helium" "Pre-install Helium browser? (0/1)" "1"
        _helium="$UI_REPLY"
        ui_input "VMware" "Pre-install vmware-workstation-jim (OBS repo)? (0/1)" "0"
        _vmware="$UI_REPLY"
    fi

    _network="network-manager"
    if [[ "$_profile" == "cli" || "$_profile" == "tiny" ]]; then
        ui_input "Network stack" "Network stack (networkd / network-manager)" "networkd"
        _network="${UI_REPLY,,}"
    fi

    _tiny_fw="full"
    [[ "$_profile" == "tiny" ]] && { ui_input "Tiny Firmware" "Include linux-firmware on tiny? (none/full)" "none"; _tiny_fw="${UI_REPLY,,}"; }

    ui_input "AUR helper" "Pre-install paru? (0/1)" "$([[ "$_profile" == "tiny" ]] && echo 0 || echo 1)"
    _paru="$UI_REPLY"
    ui_input "Security" "LSM security (none / apparmor)" "none"
    _security="${UI_REPLY,,}"
    ui_input "Btrfs snapshots" "Include openSUSE-style Snapper + grub-btrfs? (0/1)" "$([[ "$_profile" == "tiny" ]] && echo 0 || echo 1)"
    _btrfs_snap="$UI_REPLY"

    _comp="zstd"
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        ui_input "ISO Compression" "ISO rootfs compression (zstd / xz / erofs)" "$([[ "$_profile" == "tiny" ]] && echo xz || echo zstd)"
        _comp="${UI_REPLY,,}"
    else
        ui_input "Firmware" "Disk image firmware (uefi / hybrid)" "$([[ "$AVB_OUTPUT_KIND" == "removable" ]] && echo hybrid || echo uefi)"
        _firmware="${UI_REPLY,,}"
        ui_input "Root FS" "Root filesystem (ext4 / btrfs / xfs)" "ext4"
        _root_fs="${UI_REPLY,,}"
        ui_input "Disk size" "Disk image size in GB" "$([[ "$AVB_OUTPUT_KIND" == "removable" ]] && echo 16 || echo 32)"
        _disk_size="$UI_REPLY"
        ui_input "Alloc tool" "Image allocation (truncate / fallocate / dd)" "truncate"
        _alloc="${UI_REPLY,,}"
        ui_input "User mode" "User mode (build / deploy)" "deploy"
        _user_mode="${UI_REPLY,,}"
        if [[ "$AVB_OUTPUT_KIND" == "vm" ]]; then
            ui_input "VM formats" "VM exports (qcow2,vdi,vmdk,vhdx / all / none)" "qcow2"
            _vm_formats="${UI_REPLY,,}"
        fi
    fi

    ui_input "Mirror" "Arch Pacman mirror URL" "$(default_mirror_for_target)"
    _mirror="$UI_REPLY"
    ui_input "Locale" "System locale" "en_US.UTF-8"
    _locale="$UI_REPLY"
    ui_input "Keyboard" "Console keymap / XKB layout" "us"
    _kb="$UI_REPLY"
    ui_input "Interface" "Default UI mode (cli / tui)" "cli"
    _ui_mode="${UI_REPLY,,}"
    ui_input "Artifact name" "Custom output filename base (blank for auto)" ""
    _name="$UI_REPLY"

    cat > "$out_path" <<EOF
# Generated by ${SCRIPT_NAME} config wizard on $(date '+%Y-%m-%d %H:%M:%S %Z')

# --- Core ---
TARGET_ARCH_RELEASE=rolling
TARGET_ARCH=x86_64
TARGET_IMAGE_PROFILE=${_profile}
TARGET_KERNEL_FLAVOR=${_kernel}
TARGET_DESKTOP=${_desktop}
TARGET_DISPLAY_MANAGER=${_dm}
TARGET_KDE_TIER=${_kde_tier}
TARGET_GPU_NVIDIA=${_nvidia}
TARGET_NETWORK_STACK=${_network}
TARGET_ARCH_MIRROR=${_mirror}
AVB_UI_MODE=${_ui_mode}
ADVANCED_MODE=1

# --- Browsers & Extras ---
TARGET_FIREFOX=${_firefox}
TARGET_HELIUM=${_helium}
TARGET_PARU=${_paru}
TARGET_VMWARE_WORKSTATION=${_vmware}
TARGET_SECURITY=${_security}
TARGET_BTRFS_SNAPSHOTS=${_btrfs_snap}
TARGET_TINY_FIRMWARE=${_tiny_fw}
TARGET_LOCALE=${_locale}
TARGET_KEYBOARD_LAYOUT=${_kb}
EOF
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        {
            echo "TARGET_ISO_COMP=${_comp}"
            echo "TARGET_INSTALLER=$([[ "$_profile" == "cli" || "$_profile" == "tiny" ]] && echo cli || echo calamares)"
        } >> "$out_path"
    else
        {
            echo "TARGET_FIRMWARE=${_firmware}"
            echo "TARGET_ROOT_FS=${_root_fs}"
            echo "TARGET_DISK_SIZE_GB=${_disk_size}"
            echo "TARGET_IMG_ALLOC=${_alloc}"
            echo "TARGET_USER_MODE=${_user_mode}"
            if [[ -n "${_vm_formats:-}" ]]; then echo "TARGET_VM_FORMATS=${_vm_formats}"; fi
        } >> "$out_path"
    fi
    if [[ -n "$_name" ]]; then echo "TARGET_NAME=${_name}" >> "$out_path"; fi

    echo
    ui_ok "Config written to: $out_path"
    exit 0
}

# ---------------------------------------------------------------------------
# Main host & chroot orchestrators
# ---------------------------------------------------------------------------
function print_common_help_options() {
    echo "CORE OPTIONS"
    printf '  %-40s %s\n' "--arch=x86_64" "Target CPU architecture (amd64 accepted as alias)"
    printf '  %-40s %s\n' "--profile=desktop|gaming|cli|tiny" "Desktop, Gaming/SteamOS Deck Mode, CLI, or Tiny Core CLI"
    printf '  %-40s %s\n' "--kernel=NAME" "linux, lts, zen, hardened, cachyos, cachyos-lts, cachyos-bore, cachyos-bmq, cachyos-deckify"
    printf '  %-40s %s\n' "--mirror=URL" "Pacman mirror URL"
    printf '  %-40s %s\n' "--[no-]multilib" "Enable [multilib] 32-bit repository (default: yes)"
    printf '  %-40s %s\n' "--cachyos-repo / --obs-jim-repo" "Include [cachyos] or [home_jimed-rand_archlinux_Arch] repos"
    echo
    echo "DESKTOP, GAMING & BROWSERS"
    printf '  %-40s %s\n' "--desktop=NAME" "kde-plasma, gnome, cosmic, xfce, cinnamon, budgie, mate, lxqt, lxde, hyprland, sway, niri, i3, openbox, custom..."
    printf '  %-40s %s\n' "--custom-desktop=\"PKGS\"" "Custom space-separated packages for --desktop=custom"
    printf '  %-40s %s\n' "--display-manager=NAME" "auto, sddm, gdm, lightdm, cosmic-greeter, plasma-login-manager, greetd, ly, lemurs, emptty, lxdm, none"
    printf '  %-40s %s\n' "--kde=minimal|standard|full" "KDE Plasma package tier (default: standard)"
    printf '  %-40s %s\n' "--[no-]gnome-extra / --[no-]mate-extras" "Optional extra app suites for GNOME or MATE"
    printf '  %-40s %s\n' "--nvidia=none|open|proprietary|legacy" "GPU driver selection (Mesa AMD/Intel always included)"
    printf '  %-40s %s\n' "--[no-]firefox / --[no-]helium" "Pre-install Firefox & Helium (both default: yes)"
    printf '  %-40s %s\n' "--brave=none|release|origin" "Brave browser via AUR (default: none)"
    printf '  %-40s %s\n' "--[no-]librewolf / --[no-]chromium" "Pre-install LibreWolf (AUR) or Chromium"
    printf '  %-40s %s\n' "--[no-]vivaldi / --[no-]thunderbird" "Pre-install Vivaldi or Thunderbird"
    echo
    echo "ARCH TOOLS, SERVICES & SECURITY"
    printf '  %-40s %s\n' "--[no-]paru" "Pre-install paru AUR helper (default: yes on desktop/gaming/cli)"
    printf '  %-40s %s\n' "--[no-]vmware-workstation" "Install vmware-workstation-jim from OBS repo"
    printf '  %-40s %s\n' "--[no-]guest-agents" "Install qemu-guest-agent, open-vm-tools, spice-vdagent"
    printf '  %-40s %s\n' "--[no-]btrfs-snapshots" "Pre-install snapper, snap-pac, grub-btrfs (openSUSE-style)"
    printf '  %-40s %s\n' "--security=none|apparmor" "LSM MAC policy (default: none; ships arch-apparmor-migrate)"
    printf '  %-40s %s\n' "--tiny-firmware=none|full" "Firmware policy on --profile=tiny (default: none)"
    printf '  %-40s %s\n' "--network=networkd|network-manager" "Network stack for cli/tiny profiles"
    printf '  %-40s %s\n' "--[no-]openssh-server / --[no-]fwupd" "Pre-install sshd or fwupd"
    printf '  %-40s %s\n' "--[no-]cockpit / --[no-]reflector" "Pre-install Cockpit or Reflector"
    printf '  %-40s %s\n' "--[no-]bluetooth" "Pre-install BlueZ Bluetooth stack"
    echo
    echo "HYBRID ARCHISO PROFILE, UI & ADVANCED"
    printf '  %-40s %s\n' "--export-profile=DIR" "Export standard Arch Wiki archiso profile directory"
    printf '  %-40s %s\n' "--mkarchiso" "Build ISO using mkarchiso on the exported profile"
    printf '  %-40s %s\n' "--locale=LOCALE / --keyboard-layout=CODE" "Unattended locale and keymap"
    printf '  %-40s %s\n' "--ui=cli|tui / --no-color" "Terminal UI mode and color control"
    printf '  %-40s %s\n' "--[no-]screen" "Detach into GNU screen session"
    printf '  %-40s %s\n' "--advanced / --config=FILE" "Advanced mode, config file, workspace reuse"
    printf '  %-40s %s\n' "--generate-config" "Interactive config file wizard"
    printf '  %-40s %s\n' "--hooks-dir=PATH" "Custom pre-chroot / chroot hooks directory"
}

# shellcheck disable=SC2120
function host_help() {
    if [[ -n "${1:-}" ]]; then
        echo "$1"
        echo
    fi
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        iso_host_help
    else
        disk_image_host_help
    fi
    exit 0
}

function print_build_summary() {
    local label_distro="Arch Linux (Vanilla)"
    [[ "$AVB_DISTRO" == "cachyos" ]] && label_distro="CachyOS"

    ui_heading "Build configuration"
    ui_kv "Distribution"   "$label_distro (${TARGET_ARCH:-x86_64})"
    ui_kv "Profile"        "${TARGET_IMAGE_PROFILE:-desktop}"
    ui_kv "Kernel"         "${TARGET_KERNEL_FLAVOR:-linux} [${TARGET_KERNEL_PACKAGE:-linux}]"
    ui_kv "Desktop / WM"   "${TARGET_DESKTOP:-kde-plasma} (DM: ${TARGET_DISPLAY_MANAGER:-auto})"
    if ! is_cli_like_profile; then
        ui_kv "GPU / NVIDIA"  "Mesa AMD/Intel + NVIDIA=${TARGET_GPU_NVIDIA:-none}"
        ui_kv "Browsers"      "Firefox=${TARGET_FIREFOX:-1}, Helium=${TARGET_HELIUM:-1}, Brave=${TARGET_BRAVE_CHANNEL:-none}"
    elif is_tiny_profile; then
        ui_kv "Tiny CLI"      "tce-load, tce-ab, filetool, copytoram, firmware=${TARGET_TINY_FIRMWARE:-none}"
    fi
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        ui_kv "Installer"     "$([[ "${TARGET_INSTALLER:-calamares}" == "cli" ]] && echo "install-system + archinstall" || echo "Calamares + install-system + archinstall")"
        ui_kv "ISO Compress"  "${TARGET_ISO_COMP:-zstd}"
    else
        disk_image_print_summary_fields
    fi
    ui_kv "AUR (paru)"     "${TARGET_PARU:-1}"
    ui_kv "Security (LSM)" "${TARGET_SECURITY:-none}"
    ui_kv "Target name"    "${TARGET_NAME:-?}"
    ui_kv "Workspace"      "${WORKSPACE_DIR:-?}"
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        ui_kv "Output ISO" "${OUTPUT_DIR:-?}/${TARGET_NAME:-image}.iso"
    else
        ui_kv "Output"     "${OUTPUT_DIR:-?}/${TARGET_NAME:-image}.img.xz"
    fi
    echo
}

function _need_opt_val() {
    if [[ "$1" -lt 2 ]]; then
        ui_err "Option '$2' requires a value. Run '$0 --help' for usage."
        exit 1
    fi
}

function host_main() {
    local cli_kernel="" cli_release="" cli_arch="" cli_mirror="" cli_installer=""
    local cli_desktop="" cli_custom_desktop="" cli_dm="" cli_kde=""
    local cli_gnome_extra_set=0 cli_gnome_extra=0 cli_mate_extras_set=0 cli_mate_extras=0
    local cli_nvidia="" cli_brave="" cli_firefox_set=0 cli_firefox=1 cli_helium_set=0 cli_helium=1
    local cli_librewolf_set=0 cli_librewolf=0 cli_chromium_set=0 cli_chromium=0
    local cli_vivaldi_set=0 cli_vivaldi=0 cli_thunderbird_set=0 cli_thunderbird=0
    local cli_paru_set=0 cli_paru=1 cli_vmware_set=0 cli_vmware=0 cli_guest_set=0 cli_guest=0
    local cli_fwupd_set=0 cli_fwupd=0 cli_openssh_set=0 cli_openssh=0 cli_cockpit_set=0 cli_cockpit=0
    local cli_reflector_set=0 cli_reflector=0 cli_bt_set=0 cli_bt=0
    local cli_btrfs_snap_set=0 cli_btrfs_snap=1 cli_multilib_set=0 cli_multilib=1
    local cli_cachy_repo_set=0 cli_cachy_repo=0 cli_obs_repo_set=0 cli_obs_repo=0
    local cli_security="" cli_tiny_fw="" cli_comp="" cli_export_profile="" cli_mkarchiso=0
    local cli_locale="" cli_keyboard_layout="" cli_keyboard_variant=""
    local cli_config="" cli_interactive="" cli_hooks_dir="" cli_ui=""
    local cli_network="" cli_alloc="" cli_firmware="" cli_disk_size="" cli_profile=""
    local cli_root_fs="" cli_user_mode="" cli_username="" cli_password="" cli_fullname="" cli_hostname="" cli_shell="" cli_formats=""
    local cli_screen_set=0 cli_screen=0 cli_gen_config=0
    local args=()

    set_defaults

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --release=*)          cli_release="${1#--release=}"; shift ;;
            --release)            _need_opt_val $# "$1"; cli_release="$2"; shift 2 ;;
            --arch=*)             cli_arch="${1#--arch=}"; shift ;;
            --arch)               _need_opt_val $# "$1"; cli_arch="$2"; shift 2 ;;
            --mirror=*)           cli_mirror="${1#--mirror=}"; shift ;;
            --mirror)             _need_opt_val $# "$1"; cli_mirror="$2"; shift 2 ;;
            --multilib)           cli_multilib_set=1; cli_multilib=1; shift ;;
            --no-multilib)        cli_multilib_set=1; cli_multilib=0; shift ;;
            --cachyos-repo)       cli_cachy_repo_set=1; cli_cachy_repo=1; shift ;;
            --no-cachyos-repo)    cli_cachy_repo_set=1; cli_cachy_repo=0; shift ;;
            --obs-jim-repo)       cli_obs_repo_set=1; cli_obs_repo=1; shift ;;
            --kernel=*)           cli_kernel="${1#--kernel=}"; shift ;;
            --kernel)             _need_opt_val $# "$1"; cli_kernel="$2"; shift 2 ;;
            --profile=*)          cli_profile="${1#--profile=}"; shift ;;
            --profile)            _need_opt_val $# "$1"; cli_profile="$2"; shift 2 ;;
            --desktop=*)          cli_desktop="${1#--desktop=}"; shift ;;
            --desktop)            _need_opt_val $# "$1"; cli_desktop="$2"; shift 2 ;;
            --custom-desktop=*)   cli_custom_desktop="${1#--custom-desktop=}"; shift ;;
            --custom-desktop)     _need_opt_val $# "$1"; cli_custom_desktop="$2"; shift 2 ;;
            --display-manager=*)  cli_dm="${1#--display-manager=}"; shift ;;
            --display-manager)    _need_opt_val $# "$1"; cli_dm="$2"; shift 2 ;;
            --kde=*)              cli_kde="${1#--kde=}"; shift ;;
            --kde)                _need_opt_val $# "$1"; cli_kde="$2"; shift 2 ;;
            --gnome-extra)        cli_gnome_extra_set=1; cli_gnome_extra=1; shift ;;
            --no-gnome-extra)     cli_gnome_extra_set=1; cli_gnome_extra=0; shift ;;
            --mate-extras)        cli_mate_extras_set=1; cli_mate_extras=1; shift ;;
            --no-mate-extras)     cli_mate_extras_set=1; cli_mate_extras=0; shift ;;
            --nvidia=*)           cli_nvidia="${1#--nvidia=}"; shift ;;
            --nvidia)             _need_opt_val $# "$1"; cli_nvidia="$2"; shift 2 ;;
            --firefox)            cli_firefox_set=1; cli_firefox=1; shift ;;
            --no-firefox)         cli_firefox_set=1; cli_firefox=0; shift ;;
            --helium)             cli_helium_set=1; cli_helium=1; shift ;;
            --no-helium)          cli_helium_set=1; cli_helium=0; shift ;;
            --brave=*)            cli_brave="${1#--brave=}"; shift ;;
            --brave)              _need_opt_val $# "$1"; cli_brave="$2"; shift 2 ;;
            --librewolf)          cli_librewolf_set=1; cli_librewolf=1; shift ;;
            --no-librewolf)       cli_librewolf_set=1; cli_librewolf=0; shift ;;
            --chromium)           cli_chromium_set=1; cli_chromium=1; shift ;;
            --no-chromium)        cli_chromium_set=1; cli_chromium=0; shift ;;
            --vivaldi)            cli_vivaldi_set=1; cli_vivaldi=1; shift ;;
            --no-vivaldi)         cli_vivaldi_set=1; cli_vivaldi=0; shift ;;
            --thunderbird)        cli_thunderbird_set=1; cli_thunderbird=1; shift ;;
            --no-thunderbird)     cli_thunderbird_set=1; cli_thunderbird=0; shift ;;
            --paru)               cli_paru_set=1; cli_paru=1; shift ;;
            --no-paru)            cli_paru_set=1; cli_paru=0; shift ;;
            --vmware-workstation)    cli_vmware_set=1; cli_vmware=1; shift ;;
            --no-vmware-workstation) cli_vmware_set=1; cli_vmware=0; shift ;;
            --guest-agents)       cli_guest_set=1; cli_guest=1; shift ;;
            --no-guest-agents)    cli_guest_set=1; cli_guest=0; shift ;;
            --btrfs-snapshots)    cli_btrfs_snap_set=1; cli_btrfs_snap=1; shift ;;
            --no-btrfs-snapshots) cli_btrfs_snap_set=1; cli_btrfs_snap=0; shift ;;
            --fwupd)              cli_fwupd_set=1; cli_fwupd=1; shift ;;
            --no-fwupd)           cli_fwupd_set=1; cli_fwupd=0; shift ;;
            --openssh-server)     cli_openssh_set=1; cli_openssh=1; shift ;;
            --no-openssh-server)  cli_openssh_set=1; cli_openssh=0; shift ;;
            --cockpit)            cli_cockpit_set=1; cli_cockpit=1; shift ;;
            --no-cockpit)         cli_cockpit_set=1; cli_cockpit=0; shift ;;
            --reflector)          cli_reflector_set=1; cli_reflector=1; shift ;;
            --no-reflector)       cli_reflector_set=1; cli_reflector=0; shift ;;
            --bluetooth)          cli_bt_set=1; cli_bt=1; shift ;;
            --no-bluetooth)       cli_bt_set=1; cli_bt=0; shift ;;
            --security=*)         cli_security="${1#--security=}"; shift ;;
            --security)           _need_opt_val $# "$1"; cli_security="$2"; shift 2 ;;
            --tiny-firmware=*)    cli_tiny_fw="${1#--tiny-firmware=}"; shift ;;
            --tiny-firmware)      _need_opt_val $# "$1"; cli_tiny_fw="$2"; shift 2 ;;
            --comp=*)             cli_comp="${1#--comp=}"; shift ;;
            --comp)               _need_opt_val $# "$1"; cli_comp="$2"; shift 2 ;;
            --installer=*)        cli_installer="${1#--installer=}"; shift ;;
            --installer)          _need_opt_val $# "$1"; cli_installer="$2"; shift 2 ;;
            --export-profile=*)   cli_export_profile="${1#--export-profile=}"; shift ;;
            --export-profile)     _need_opt_val $# "$1"; cli_export_profile="$2"; shift 2 ;;
            --mkarchiso)          cli_mkarchiso=1; shift ;;
            --locale=*)           cli_locale="${1#--locale=}"; shift ;;
            --locale)             _need_opt_val $# "$1"; cli_locale="$2"; shift 2 ;;
            --keyboard-layout=*)  cli_keyboard_layout="${1#--keyboard-layout=}"; shift ;;
            --keyboard-layout)    _need_opt_val $# "$1"; cli_keyboard_layout="$2"; shift 2 ;;
            --keyboard-variant=*) cli_keyboard_variant="${1#--keyboard-variant=}"; shift ;;
            --keyboard-variant)   _need_opt_val $# "$1"; cli_keyboard_variant="$2"; shift 2 ;;
            --network=*)          cli_network="${1#--network=}"; shift ;;
            --network)            _need_opt_val $# "$1"; cli_network="$2"; shift 2 ;;
            --root-fs=*)          cli_root_fs="${1#--root-fs=}"; shift ;;
            --root-fs)            _need_opt_val $# "$1"; cli_root_fs="$2"; shift 2 ;;
            --alloc-tool=*)       cli_alloc="${1#--alloc-tool=}"; shift ;;
            --alloc-tool)         _need_opt_val $# "$1"; cli_alloc="$2"; shift 2 ;;
            --firmware=*)         cli_firmware="${1#--firmware=}"; shift ;;
            --firmware)           _need_opt_val $# "$1"; cli_firmware="$2"; shift 2 ;;
            --disk-size=*)        cli_disk_size="${1#--disk-size=}"; shift ;;
            --disk-size)          _need_opt_val $# "$1"; cli_disk_size="$2"; shift 2 ;;
            --user-mode=*)        cli_user_mode="${1#--user-mode=}"; shift ;;
            --user-mode)          _need_opt_val $# "$1"; cli_user_mode="$2"; shift 2 ;;
            --username=*)         cli_username="${1#--username=}"; shift ;;
            --username)           _need_opt_val $# "$1"; cli_username="$2"; shift 2 ;;
            --password=*)         cli_password="${1#--password=}"; shift ;;
            --password)           _need_opt_val $# "$1"; cli_password="$2"; shift 2 ;;
            --fullname=*)         cli_fullname="${1#--fullname=}"; shift ;;
            --fullname)           _need_opt_val $# "$1"; cli_fullname="$2"; shift 2 ;;
            --hostname=*)         cli_hostname="${1#--hostname=}"; shift ;;
            --hostname)           _need_opt_val $# "$1"; cli_hostname="$2"; shift 2 ;;
            --shell=*)            cli_shell="${1#--shell=}"; shift ;;
            --shell)              _need_opt_val $# "$1"; cli_shell="$2"; shift 2 ;;
            --formats=*)          cli_formats="${1#--formats=}"; shift ;;
            --formats)            _need_opt_val $# "$1"; cli_formats="$2"; shift 2 ;;
            --ui=*)               cli_ui="${1#--ui=}"; shift ;;
            --ui)                 _need_opt_val $# "$1"; cli_ui="$2"; shift 2 ;;
            --no-color)           ui_disable_color; shift ;;
            --screen)             cli_screen_set=1; cli_screen=1; shift ;;
            --no-screen)          cli_screen_set=1; cli_screen=0; shift ;;
            --config=*)           cli_config="${1#--config=}"; shift ;;
            --config)             _need_opt_val $# "$1"; cli_config="$2"; shift 2 ;;
            --interactive)        cli_interactive="1"; shift ;;
            --no-interactive)     cli_interactive="0"; shift ;;
            --hooks-dir=*)        cli_hooks_dir="${1#--hooks-dir=}"; shift ;;
            --hooks-dir)          _need_opt_val $# "$1"; cli_hooks_dir="$2"; shift 2 ;;
            --advanced)           export ADVANCED_MODE=1; ADVANCED_MODE_EXPLICIT=1; shift ;;
            --generate-config)    cli_gen_config=1; shift ;;
            -h|--help)            host_help "" ;;
            --)                   shift; args+=("$@"); break ;;
            --*)
                ui_err "Unknown option '$1'. Run '$0 --help' to see supported options."
                exit 1
                ;;
            *)                    args+=("$1"); shift ;;
        esac
    done
    set -- "${args[@]}"

    if [[ -n "$cli_ui" ]]; then
        export AVB_UI_MODE="$cli_ui"
        normalize_ui_mode
    fi

    if [[ "$cli_gen_config" -eq 1 ]]; then
        export ADVANCED_MODE=1
        [[ "$cli_interactive" == "1" ]] && FORCE_INTERACTIVE=1
        CLI_CONFIG_PATH="$cli_config" generate_config_wizard
    fi

    if [[ "${AVB_FORCE_NONINTERACTIVE_RUN:-0}" == "1" ]]; then
        ADVANCED_MODE_EXPLICIT=1
        exec 0</dev/null
        export NO_CONFIRM=1
    elif [[ "$ADVANCED_MODE_EXPLICIT" -eq 0 ]]; then
        interactive_mode_pick
    fi

    local default_cfg
    default_cfg="$(default_config_filename)"
    if [[ "${ADVANCED_MODE:-0}" == "1" ]]; then
        if [[ -n "$cli_config" ]]; then
            load_config_file "$cli_config"
        elif [[ -f "$SCRIPT_DIR/$default_cfg" ]]; then
            load_config_file "$SCRIPT_DIR/$default_cfg"
        fi
    elif [[ -n "$cli_config" ]]; then
        ui_warn "--config requires --advanced mode. Ignoring config file."
    fi

    if [[ "${AVB_FORCE_NONINTERACTIVE_RUN:-0}" == "1" ]]; then
        FORCE_INTERACTIVE=0
    elif [[ "${ADVANCED_MODE:-0}" != "1" ]]; then
        if [[ -n "$cli_interactive" ]] || [[ -n "${INTERACTIVE:-}" ]]; then
            ui_warn "--interactive / --no-interactive require --advanced mode. Ignoring."
        fi
    elif [[ "$cli_interactive" == "0" ]] || [[ "${INTERACTIVE:-}" == "0" && -z "$cli_interactive" ]]; then
        exec 0</dev/null
        export NO_CONFIRM=1
    elif [[ "$cli_interactive" == "1" ]] || [[ "${INTERACTIVE:-}" == "1" ]]; then
        FORCE_INTERACTIVE=1
    fi

    resolve_ui_mode
    avb_apply_tui_theme "${AVB_DISTRO:-arch}"

    # CLI > config > env > prompts > defaults
    [[ -n "$cli_hooks_dir" ]]           && HOOKS_DIR="$cli_hooks_dir"
    [[ -n "$cli_release" ]]             && export TARGET_ARCH_RELEASE="$cli_release"
    [[ -n "$cli_arch" ]]                && export TARGET_ARCH="$cli_arch"
    [[ -n "$cli_mirror" ]]              && export TARGET_ARCH_MIRROR="$cli_mirror"
    [[ "$cli_multilib_set" -eq 1 ]]     && export TARGET_MULTILIB="$cli_multilib"
    [[ "$cli_cachy_repo_set" -eq 1 ]]   && export TARGET_CACHYOS_REPO="$cli_cachy_repo"
    [[ "$cli_obs_repo_set" -eq 1 ]]     && export TARGET_OBS_JIM_REPO="$cli_obs_repo"
    [[ -n "$cli_kernel" ]]              && export TARGET_KERNEL_FLAVOR="$cli_kernel"
    [[ -n "$cli_profile" ]]             && export TARGET_IMAGE_PROFILE="$cli_profile"
    [[ -n "$cli_desktop" ]]             && export TARGET_DESKTOP="$cli_desktop"
    [[ -n "$cli_custom_desktop" ]]      && export TARGET_CUSTOM_DESKTOP_PKGS="$cli_custom_desktop"
    [[ -n "$cli_dm" ]]                  && export TARGET_DISPLAY_MANAGER="$cli_dm"
    [[ -n "$cli_kde" ]]                 && export TARGET_KDE_TIER="$cli_kde"
    [[ "$cli_gnome_extra_set" -eq 1 ]]  && export TARGET_GNOME_EXTRAS="$cli_gnome_extra"
    [[ "$cli_mate_extras_set" -eq 1 ]]  && export TARGET_MATE_EXTRAS="$cli_mate_extras"
    [[ -n "$cli_nvidia" ]]              && export TARGET_GPU_NVIDIA="$cli_nvidia"
    [[ "$cli_firefox_set" -eq 1 ]]      && export TARGET_FIREFOX="$cli_firefox"
    [[ "$cli_helium_set" -eq 1 ]]       && export TARGET_HELIUM="$cli_helium"
    [[ -n "$cli_brave" ]]               && export TARGET_BRAVE_CHANNEL="$cli_brave"
    [[ "$cli_librewolf_set" -eq 1 ]]    && export TARGET_LIBREWOLF="$cli_librewolf"
    [[ "$cli_chromium_set" -eq 1 ]]     && export TARGET_CHROMIUM="$cli_chromium"
    [[ "$cli_vivaldi_set" -eq 1 ]]      && export TARGET_VIVALDI="$cli_vivaldi"
    [[ "$cli_thunderbird_set" -eq 1 ]]  && export TARGET_THUNDERBIRD="$cli_thunderbird"
    [[ "$cli_paru_set" -eq 1 ]]         && export TARGET_PARU="$cli_paru"
    [[ "$cli_vmware_set" -eq 1 ]]       && export TARGET_VMWARE_WORKSTATION="$cli_vmware"
    [[ "$cli_guest_set" -eq 1 ]]        && export TARGET_GUEST_AGENTS="$cli_guest"
    [[ "$cli_btrfs_snap_set" -eq 1 ]]   && export TARGET_BTRFS_SNAPSHOTS="$cli_btrfs_snap"
    [[ "$cli_fwupd_set" -eq 1 ]]        && export TARGET_FWUPD="$cli_fwupd"
    [[ "$cli_openssh_set" -eq 1 ]]      && export TARGET_OPENSSH_SERVER="$cli_openssh"
    [[ "$cli_cockpit_set" -eq 1 ]]      && export TARGET_COCKPIT="$cli_cockpit"
    [[ "$cli_reflector_set" -eq 1 ]]    && export TARGET_REFLECTOR="$cli_reflector"
    [[ "$cli_bt_set" -eq 1 ]]           && export TARGET_BLUETOOTH="$cli_bt"
    [[ -n "$cli_security" ]]            && export TARGET_SECURITY="$cli_security"
    [[ -n "$cli_tiny_fw" ]]             && export TARGET_TINY_FIRMWARE="$cli_tiny_fw"
    [[ -n "$cli_comp" ]]                && export TARGET_ISO_COMP="$cli_comp"
    [[ -n "$cli_installer" ]]           && export TARGET_INSTALLER="$cli_installer"
    [[ -n "$cli_export_profile" ]]      && export TARGET_EXPORT_PROFILE="$cli_export_profile"
    [[ "$cli_mkarchiso" -eq 1 ]]        && RUN_MKARCHISO=1
    [[ -n "$cli_locale" ]]              && export TARGET_LOCALE="$cli_locale"
    [[ -n "$cli_keyboard_layout" ]]     && export TARGET_KEYBOARD_LAYOUT="$cli_keyboard_layout"
    [[ -n "$cli_keyboard_variant" ]]    && export TARGET_KEYBOARD_VARIANT="$cli_keyboard_variant"
    [[ -n "$cli_network" ]]             && export TARGET_NETWORK_STACK="$cli_network"
    [[ -n "$cli_root_fs" ]]             && export TARGET_ROOT_FS="$cli_root_fs"
    [[ -n "$cli_alloc" ]]               && export TARGET_IMG_ALLOC="$cli_alloc"
    [[ -n "$cli_firmware" ]]            && export TARGET_FIRMWARE="$cli_firmware"
    [[ -n "$cli_disk_size" ]]           && export TARGET_DISK_SIZE_GB="$cli_disk_size"
    [[ -n "$cli_user_mode" ]]           && export TARGET_USER_MODE="$cli_user_mode"
    [[ -n "$cli_username" ]]            && export TARGET_USERNAME="$cli_username"
    [[ -n "$cli_password" ]]            && export TARGET_USER_PASSWORD="$cli_password"
    [[ -n "$cli_fullname" ]]            && export TARGET_USER_FULLNAME="$cli_fullname"
    [[ -n "$cli_hostname" ]]            && export TARGET_HOSTNAME="$cli_hostname"
    [[ -n "$cli_shell" ]]               && export TARGET_SHELL="$cli_shell"
    [[ -n "$cli_formats" ]]             && export TARGET_VM_FORMATS="$cli_formats"

    cd "$SCRIPT_DIR" || exit 1
    resolve_workspace_paths

    local title_distro="Arch Linux" title_kind="ISO"
    [[ "$AVB_DISTRO" == "cachyos" ]] && title_distro="CachyOS"
    case "$AVB_OUTPUT_KIND" in
        vm)        title_kind="VM Image" ;;
        removable) title_kind="Removable Image" ;;
    esac
    ui_banner "${title_distro} ${title_kind} Builder"
    ui_kv "Script"     "$0"
    ui_kv "Workspace"  "$WORKSPACE_DIR"
    ui_kv "Output dir" "$OUTPUT_DIR"
    ui_kv "Started at" "$(date '+%Y-%m-%d %H:%M:%S %Z')"

    resolve_release_choice
    assert_supported_release || exit 1
    resolve_arch_choice
    resolve_mirror_default
    resolve_profile_choice
    resolve_network_stack_choice
    if [[ "$AVB_OUTPUT_KIND" != "iso" ]]; then
        disk_image_resolve_options
    fi
    resolve_kernel_choice
    resolve_desktop_choice
    normalize_desktop_variant
    resolve_display_manager_choice
    resolve_desktop_suboptions
    resolve_browser_selection
    resolve_gpu_and_extras_choices
    if [[ "$AVB_OUTPUT_KIND" != "iso" ]]; then
        disk_image_resolve_credentials
    fi
    if [[ -z "${TARGET_NAME:-}" ]]; then
        export TARGET_NAME
        TARGET_NAME="$(default_target_name)"
    fi

    check_common_settings
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        iso_check_settings
    else
        disk_image_check_settings
    fi
    set_target_kernel_package_from_flavor
    local start_index end_index
    parse_cmd_range HOST_CMD host_help "$@"
    check_host_user

    print_build_summary
    ui_info "Phases to run: ${HOST_CMD[*]:$start_index:$((end_index - start_index))}"

    local req_gb avail_gb
    req_gb="$(avb_single_build_req_gb "$AVB_OUTPUT_KIND" "${TARGET_DISK_SIZE_GB:-16}" "${TARGET_VM_FORMATS:-qcow2}" "${TARGET_IMAGE_PROFILE:-desktop}")"
    avail_gb="$(avb_available_gb "$WORKSPACE_DIR")"
    ui_info "Storage check: ${avail_gb} GB free on workspace filesystem (recommended >= ${req_gb} GB for this build)."
    if (( avail_gb < req_gb )); then
        ui_warn "Low free disk space (${avail_gb} GB free < ${req_gb} GB recommended)."
        avb_print_low_space_tips
    fi

    if [[ -z "${STY:-}" && -z "${AVB_IN_SCREEN:-}" ]]; then
        local launch_in_screen=0
        if [[ "$cli_screen_set" -eq 1 && "$cli_screen" -eq 1 ]]; then
            launch_in_screen=1
        elif [[ "$cli_screen_set" -eq 0 && "${LAUNCHED_FROM_START_HERE:-0}" -eq 0 ]] && prompts_enabled && avb_screen_available; then
            if ui_confirm "Detach and run this build inside a GNU screen session?" n; then
                launch_in_screen=1
            fi
        fi

        if [[ "$launch_in_screen" -eq 1 ]]; then
            local sess_name="avb-${AVB_DISTRO}-${AVB_OUTPUT_KIND}-${DATE}"
            local log_file
            log_file="$(invoking_user_home)/avb-logs/${sess_name}.log"
            local -a screen_stage_args=()
            if (( end_index - start_index == 1 )); then
                screen_stage_args=("${HOST_CMD[$start_index]}")
            else
                screen_stage_args=("${HOST_CMD[$start_index]}" "-" "${HOST_CMD[$((end_index - 1))]}")
            fi
            local screen_log_dir screen_env_file=""
            screen_log_dir="$(dirname "$log_file")"
            mkdir -p "$screen_log_dir"
            screen_env_file="$(mktemp "${screen_log_dir}/.${sess_name}.env.XXXXXX")"
            chmod 0600 "$screen_env_file"
            {
                printf 'export AVB_IN_SCREEN=1 AVB_FORCE_NONINTERACTIVE_RUN=1 NO_CONFIRM=1 LAUNCHED_FROM_START_HERE=0 AVB_UI_MODE=cli\n'
                printf 'unset DIALOGRC\n'
                export ADVANCED_MODE="${ADVANCED_MODE:-0}"
                export ARCHISO_BUILDER_WORKSPACE="${WORKSPACE_DIR%/*}" AVB_OUTPUT_DIR="${OUTPUT_DIR}"
                local evar
                for evar in ADVANCED_MODE ARCHISO_BUILDER_WORKSPACE AVB_OUTPUT_DIR HOOKS_DIR GRUB_LIVEBOOT_LABEL; do
                    if [[ -n "${!evar+x}" ]]; then
                        printf 'export %s=%q\n' "$evar" "${!evar}"
                    fi
                done
                while IFS= read -r evar; do
                    printf 'export %s=%q\n' "$evar" "${!evar}"
                done < <(compgen -v TARGET_)
            } > "$screen_env_file"
            local screen_runner
            screen_runner="set -a; source $(printf '%q' "$screen_env_file"); set +a; rm -f $(printf '%q' "$screen_env_file"); exec $(printf '%q' "${SCRIPT_DIR}/${SCRIPT_NAME}")"
            local s_arg
            for s_arg in "${screen_stage_args[@]}"; do
                screen_runner+=" $(printf '%q' "$s_arg")"
            done
            avb_launch_screen_session "$sess_name" "$log_file" bash -c "$screen_runner"
            ui_ok "Started GNU screen session: ${sess_name}"
            ui_info "Attach with: screen -r ${sess_name}"
            ui_info "Log file:    ${log_file}"
            exit 0
        fi
    fi

    echo
    if prompts_enabled && [[ "${NO_CONFIRM:-0}" != "1" ]]; then
        if ! ui_confirm "Start build now?" y; then
            echo
            ui_info "Build cancelled by user. No changes were made."
            exit 0
        fi
    fi

    HOST_ABORT_CLEANUP_DONE=0
    trap host_build_exit_trap EXIT
    trap 'host_build_signal_trap 130' INT
    trap 'host_build_signal_trap 143' TERM

    setup_sudo_keepalive

    local total=$((end_index - start_index))
    local i
    for ((i=start_index; i<end_index; i++)); do
        ui_step "$((i - start_index + 1))" "$total" "${HOST_CMD[i]}"
        "${HOST_CMD[i]}"
    done

    if [[ -n "${TARGET_EXPORT_PROFILE:-}" ]]; then
        export_archiso_profile "$TARGET_EXPORT_PROFILE"
    fi

    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        iso_print_build_result
    else
        disk_image_print_build_result
    fi
    cachyos_print_notes
}

function chroot_help() {
    echo "Supported commands: ${CHROOT_CMD[*]}"
    echo
    echo "Syntax: $0 --chroot-internal [start_cmd] [-] [end_cmd]"
    exit 0
}

function chroot_main() {
    shift
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        chroot_help
    fi
    set_defaults
    export TARGET_ARCH="${TARGET_ARCH:-x86_64}"
    export TARGET_IMAGE_PROFILE="${TARGET_IMAGE_PROFILE:-desktop}"
    export TARGET_DESKTOP="${TARGET_DESKTOP:-kde-plasma}"
    export TARGET_DISPLAY_MANAGER="${TARGET_DISPLAY_MANAGER:-auto}"
    export TARGET_KDE_TIER="${TARGET_KDE_TIER:-standard}"
    export TARGET_INSTALLER="${TARGET_INSTALLER:-calamares}"
    resolve_mirror_default
    normalize_arch_variant
    normalize_desktop_variant
    check_common_settings
    if [[ "$AVB_OUTPUT_KIND" == "iso" ]]; then
        iso_check_settings
    else
        disk_image_check_settings
    fi
    set_target_kernel_package_from_flavor

    if [[ "$(id -u)" -ne 0 ]]; then
        ui_err "The chroot phase must run as root."
        exit 1
    fi
    export HOME=/root
    export LC_ALL=C.UTF-8

    local start_index end_index
    parse_cmd_range CHROOT_CMD chroot_help "$@"

    local i
    for ((i=start_index; i<end_index; i++)); do
        "${CHROOT_CMD[i]}"
    done

    echo "$0 --chroot-internal - Chroot phase done."
}
