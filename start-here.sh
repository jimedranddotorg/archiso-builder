#!/bin/bash
# start-here.sh -- guided launcher & GNU screen multi-build orchestrator for archiso-builder.
set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0" 2>/dev/null || (cd -- "$(dirname -- "$0")" && printf '%s/%s\n' "$(pwd -P)" "$(basename -- "$0")"))")"
# shellcheck source=scripts/lib/ui.sh
source "$SCRIPT_DIR/scripts/lib/ui.sh"

_avb_host_arch() {
    local m="${AVB_HOST_ARCH:-$(uname -m)}"
    case "$m" in
        x86_64|amd64)   echo "x86_64" ;;
        aarch64|arm64)  echo "aarch64" ;;
        *)              echo "$m" ;;
    esac
}

show_start_help() {
    local self="$0"
    cat <<EOF
start-here.sh - Guided launcher and multi-build orchestrator for Vanilla Arch & CachyOS images.

USAGE
  ${self} [--distro=arch|cachyos] [--output=iso|vm|removable] [--arch=x86_64] [builder options...]
  ${self} --create-config [--distro=...] [--output=...] [--config=FILE]
  ${self} --multi-build [--advanced] [--ui=cli|tui]

OPTIONS
  --distro=arch|cachyos          Target distribution (asked on TTY; default: arch). Env: BUILD_DISTRO
  --output=iso|vm|removable      Target artifact (asked on TTY; default: iso). Env: BUILD_OUTPUT
  --arch=x86_64                  Target CPU architecture (default: x86_64; amd64 accepted as alias)
  --ui=cli|tui                   Clean terminal prompts or whiptail/dialog TUI. Env: AVB_UI_MODE
  --no-color                     Disable colored terminal output (also respects NO_COLOR)
  --screen / --no-screen         Run a single build inside a detached GNU screen session
  --multi-build                  Queue multiple concurrent builds in GNU screen (requires >= 2x space)
  --create-config                Run the selected builder's config wizard (no sudo/deps installed)
    (--generate-config)
  --advanced                     Enable advanced mode (categorized DE/WM menus, config loading, workspace reuse)
  -h, --help                     Show this help and exit

HOSTS
  Arch Linux / CachyOS           Runs natively via pacstrap + arch-chroot + xorriso / mkarchiso
  macOS (Intel / Apple Silicon)  Auto-launches inside a privileged archlinux:latest container via Docker

BUILDERS
  arch     iso        -> scripts/build.sh                 cachyos  iso        -> scripts/build-cachyos.sh
  arch     vm         -> scripts/build-vm.sh              cachyos  vm         -> scripts/build-cachyos-vm.sh
  arch     removable  -> scripts/build-removable.sh       cachyos  removable  -> scripts/build-cachyos-removable.sh

EXAMPLES
  $ ${self}
  $ ${self} --distro=arch --output=iso --profile=desktop --desktop=kde-plasma -
  $ ${self} --distro=arch --output=iso --profile=gaming -
  $ ${self} --distro=cachyos --output=vm --formats=qcow2 -
  $ ${self} --distro=arch --output=iso --profile=tiny --tiny-firmware=none -
  $ ${self} --multi-build

LEARN MORE
  Run './scripts/build.sh --help' (or any builder script with --help) for builder-specific flags.
EOF
}

_avb_run_in_docker_arch() {
    local out_dir="${AVB_OUTPUT_DIR:-${UVB_OUTPUT_DIR:-$HOME/archiso-builder-out}}"
    if ! command -v docker >/dev/null 2>&1; then
        ui_err "Non-Arch/macOS host requires Docker (running 'archlinux:latest') to execute pacstrap/arch-chroot."
        exit 1
    fi
    if ! docker info >/dev/null 2>&1; then
        ui_err "Docker CLI is installed, but the Docker daemon is not running."
        exit 1
    fi
    mkdir -p "$out_dir"
    ui_info "Launching inside archlinux:latest container (--platform linux/amd64) ..."
    ui_info "Artifacts will be written to: ${out_dir}"

    local -a docker_args=(
        run --rm --privileged
        --platform "linux/amd64"
        -v "${SCRIPT_DIR}:/workspace-repo"
        -v "${out_dir}:/out"
        -v "avb-docker-workspace:/var/cache/archiso-builder"
        -v "avb-docker-pkgcache:/var/cache/pacman/pkg"
        -v "/dev:/dev"
        -e "AVB_OUTPUT_DIR=/out"
    )
    if [[ -t 0 && -t 1 ]]; then
        docker_args+=(-it)
    elif [[ -t 0 ]]; then
        docker_args+=(-i)
    fi
    local ev
    for ev in TERM NO_COLOR AVB_UI_MODE BUILD_DISTRO BUILD_OUTPUT ADVANCED_MODE \
              NO_CONFIRM INTERACTIVE AVB_FORCE_NONINTERACTIVE_RUN; do
        if [[ -n "${!ev:-}" ]]; then docker_args+=(-e "${ev}=${!ev}"); fi
    done
    while IFS='=' read -r ev _; do
        case "$ev" in
            TARGET_*|GRUB_LIVEBOOT_LABEL)
                if [[ -n "${!ev:-}" ]]; then docker_args+=(-e "${ev}=${!ev}"); fi
                ;;
        esac
    done < <(env)

    exec docker "${docker_args[@]}" "${AVB_CONTAINER_IMAGE:-archlinux:latest}" \
        bash -c 'if [ ! -f /etc/pacman.d/gnupg/trustdb.gpg ]; then pacman-key --init && pacman-key --populate archlinux; fi; pacman -Sy --noconfirm --needed bash && exec /workspace-repo/start-here.sh "$@"' _ "$@"
}

for arg in "$@"; do
    case "$arg" in
        -h|--help)
            show_start_help
            exit 0
            ;;
    esac
done

if [[ "${AVB_HOST_OS:-$(uname -s)}" == "Darwin" ]] || ! command -v pacman >/dev/null 2>&1; then
    _avb_run_in_docker_arch "$@"
fi

_start_need_arg() {
    if [[ "$1" -lt 2 ]]; then
        ui_err "Option '$2' requires a value. Run '$0 --help' for usage."
        exit 1
    fi
}

GENERATE_CONFIG=0
ADVANCE_REQUESTED=0
MULTI_BUILD_REQUESTED=0
SCREEN_SET=0
SCREEN_WANT=0
NEED_MKARCHISO=0
CLI_UI=""
CLI_ARCH=""
BUILD_DISTRO="${BUILD_DISTRO:-}"
BUILD_OUTPUT="${BUILD_OUTPUT:-}"
PASS_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            show_start_help
            exit 0
            ;;
        --distro=*)          BUILD_DISTRO="${1#--distro=}"; shift ;;
        --distro)            _start_need_arg $# "$1"; BUILD_DISTRO="$2"; shift 2 ;;
        --output=*)          BUILD_OUTPUT="${1#--output=}"; shift ;;
        --output)            _start_need_arg $# "$1"; BUILD_OUTPUT="$2"; shift 2 ;;
        --arch=*)            CLI_ARCH="${1#--arch=}"; PASS_ARGS+=("$1"); shift ;;
        --arch)              _start_need_arg $# "$1"; CLI_ARCH="$2"; PASS_ARGS+=("$1" "$2"); shift 2 ;;
        --ui=*)              CLI_UI="${1#--ui=}"; PASS_ARGS+=("$1"); shift ;;
        --ui)                _start_need_arg $# "$1"; CLI_UI="$2"; PASS_ARGS+=("$1" "$2"); shift 2 ;;
        --no-color)          ui_disable_color; PASS_ARGS+=("$1"); shift ;;
        --screen)            SCREEN_SET=1; SCREEN_WANT=1; shift ;;
        --no-screen)         SCREEN_SET=1; SCREEN_WANT=0; PASS_ARGS+=("$1"); shift ;;
        --multi-build)       MULTI_BUILD_REQUESTED=1; shift ;;
        --mkarchiso)         NEED_MKARCHISO=1; PASS_ARGS+=("$1"); shift ;;
        --create-config|--generate-config) GENERATE_CONFIG=1; shift ;;
        --advanced)          ADVANCE_REQUESTED=1; PASS_ARGS+=("$1"); shift ;;
        --no-interactive)    exec 0</dev/null; FORCE_INTERACTIVE=0; PASS_ARGS+=("$1"); shift ;;
        --interactive)       FORCE_INTERACTIVE=1; PASS_ARGS+=("$1"); shift ;;
        *)                   PASS_ARGS+=("$1"); shift ;;
    esac
done

[[ "$GENERATE_CONFIG" -eq 1 ]] && PASS_ARGS+=("--generate-config")

if [[ -n "$CLI_ARCH" ]]; then
    case "${CLI_ARCH,,}" in
        x86_64|amd64|x64) ;;
        *)
            ui_err "Invalid architecture '${CLI_ARCH}'. Only x86_64 (amd64 alias) is supported."
            exit 1
            ;;
    esac
fi

if [[ -n "$CLI_UI" ]]; then
    export AVB_UI_MODE="$CLI_UI"
    normalize_ui_mode
fi

if [[ -n "$BUILD_DISTRO" ]]; then
    case "${BUILD_DISTRO,,}" in
        arch|archlinux|vanilla) BUILD_DISTRO="arch" ;;
        cachy|cachy-os|cachyos) BUILD_DISTRO="cachyos" ;;
        *)
            ui_err "Invalid distribution '${BUILD_DISTRO}'. Use --distro=arch or --distro=cachyos."
            exit 1
            ;;
    esac
fi

if [[ -n "$BUILD_OUTPUT" ]]; then
    case "${BUILD_OUTPUT,,}" in
        iso)                              BUILD_OUTPUT="iso" ;;
        vm)                               BUILD_OUTPUT="vm" ;;
        removable|removable-media|usb|sd) BUILD_OUTPUT="removable" ;;
        *)
            ui_err "Invalid output type '${BUILD_OUTPUT}'. Use --output=iso|vm|removable."
            exit 1
            ;;
    esac
fi

if [[ "$MULTI_BUILD_REQUESTED" -eq 1 ]] && ! prompts_enabled; then
    ui_err "--multi-build requires an interactive terminal (stdin must be a TTY)."
    exit 1
fi

resolve_builder_script() {
    local d="$1" o="$2"
    case "${d}-${o}" in
        arch-iso)           echo "build.sh" ;;
        arch-vm)            echo "build-vm.sh" ;;
        arch-removable)     echo "build-removable.sh" ;;
        cachyos-iso)        echo "build-cachyos.sh" ;;
        cachyos-vm)         echo "build-cachyos-vm.sh" ;;
        cachyos-removable)  echo "build-cachyos-removable.sh" ;;
        *)
            ui_err "Internal error: unsupported target '${d}-${o}'."
            exit 1
            ;;
    esac
}

install_host_deps() {
    local outputs_csv="$1"
    local need_screen="$2"

    local -a deps=(arch-install-scripts pacman)
    local o
    for o in ${outputs_csv//,/ }; do
        case "$o" in
            iso)       deps+=(squashfs-tools erofs-utils libisoburn dosfstools mtools grub) ;;
            removable) deps+=(parted dosfstools e2fsprogs btrfs-progs rsync xz) ;;
            vm)        deps+=(parted dosfstools e2fsprogs btrfs-progs rsync xz qemu-img) ;;
        esac
    done
    [[ "$NEED_MKARCHISO" -eq 1 ]] && deps+=(archiso)
    [[ "$need_screen" == "1" ]] && deps+=(screen)

    local -a uniq_deps=() missing=()
    local d seen u
    for d in "${deps[@]}"; do
        seen=0
        for u in "${uniq_deps[@]+"${uniq_deps[@]}"}"; do
            if [[ "$u" == "$d" ]]; then seen=1; break; fi
        done
        if [[ "$seen" -eq 0 ]]; then uniq_deps+=("$d"); fi
    done

    for d in "${uniq_deps[@]}"; do
        if ! pacman -Qi "$d" >/dev/null 2>&1; then
            missing+=("$d")
        fi
    done

    if (( ${#missing[@]} > 0 )); then
        ui_info "Installing missing host dependencies via pacman: ${missing[*]}"
        if [[ "$(id -u)" -eq 0 ]]; then
            pacman -Sy --noconfirm --needed "${missing[@]}"
        else
            sudo pacman -Sy --noconfirm --needed "${missing[@]}"
        fi
    fi
}

pick_distro_interactive() {
    local suffix="${1:-}"
    ui_menu "Distribution${suffix}" "Select which Arch distribution to build:" "arch" \
        "arch"    "Vanilla Arch Linux ([core], [extra], [multilib] + optional CachyOS kernels/gaming)" \
        "cachyos" "CachyOS (full [cachyos] tuned stack, kernels, scx schedulers & Deckify)"
}

pick_output_interactive() {
    local suffix="${1:-}"
    ui_menu "Output type${suffix}" "Select target artifact:" "iso" \
        "iso"       "Live-installer ISO (USB / DVD / PXE / VM — GRUB BIOS+UEFI hybrid)" \
        "vm"        "VM disk image (.img.xz + .qcow2.xz/.vdi.xz/.vmdk.xz/.vhdx.xz)" \
        "removable" "Removable-media image (.img.xz for USB sticks / SD / CF)"
}

run_multi_build_wizard() {
    local ws_check_path="${ARCHISO_BUILDER_WORKSPACE:-${AVB_WORKSPACE:-/var/cache/archiso-builder}}"
    [[ "$ADVANCE_REQUESTED" -eq 1 && -z "${ARCHISO_BUILDER_WORKSPACE:-}" ]] && ws_check_path="${HOME}/avb-workspace"

    local avail_gb
    avail_gb="$(avb_available_gb "$ws_check_path")"
    local min_multi_gb=24 # 2 x 12 GB minimum baseline

    if (( avail_gb < min_multi_gb )); then
        ui_warn "Multi-build requires at least 2x storage (${min_multi_gb} GB+ free; only ${avail_gb} GB available at ${ws_check_path})."
        avb_print_low_space_tips
        ui_info "Run a single build in GNU screen (--screen) or foreground instead."
        exit 1
    fi

    ui_banner "GNU screen Multi-Build Queue (${avail_gb} GB available)"

    local -a queue_scripts=() queue_labels=() queue_args=() queue_outputs=()
    local total_req_gb=0 idx=1

    while true; do
        ui_heading "Configure build #${idx}"
        local q_distro q_output q_prof q_kern q_desk
        pick_distro_interactive " (#${idx})"
        q_distro="$UI_REPLY"
        avb_apply_tui_theme "$q_distro"
        pick_output_interactive " (#${idx})"
        q_output="$UI_REPLY"

        ui_menu "Profile (#${idx})" "Select profile:" "desktop" \
            "desktop" "Full graphical desktop" \
            "gaming"  "Gaming / SteamOS Deck Mode" \
            "cli"     "Full CLI / TTY-only" \
            "tiny"    "Tiny Core-style CLI (tce-load + filetool + copytoram)"
        q_prof="$UI_REPLY"

        if [[ "$q_distro" == "cachyos" ]]; then
            local def_k="cachyos"
            [[ "$q_prof" == "gaming" ]] && def_k="cachyos-deckify"
            ui_menu "Kernel (#${idx})" "Select kernel:" "$def_k" \
                "cachyos" "linux-cachyos" "cachyos-lts" "linux-cachyos-lts" \
                "cachyos-deckify" "linux-cachyos-deckify" "linux" "Vanilla linux"
        else
            ui_menu "Kernel (#${idx})" "Select kernel:" "linux" \
                "linux" "Mainline linux" "lts" "linux-lts" "zen" "linux-zen" \
                "hardened" "linux-hardened" "cachyos" "Optional linux-cachyos"
        fi
        q_kern="$UI_REPLY"

        q_desk="cli"
        local desk_arg=""
        if [[ "$q_prof" == "desktop" || "$q_prof" == "gaming" ]]; then
            ui_menu "Desktop (#${idx})" "Select desktop / WM:" "kde-plasma" \
                "kde-plasma" "KDE Plasma" "gnome" "GNOME" "cosmic" "COSMIC" \
                "xfce" "XFCE 4" "hyprland" "Hyprland" "sway" "Sway" "niri" "Niri" "i3" "i3-wm"
            q_desk="$UI_REPLY"
            desk_arg=" --desktop=${q_desk}"
        fi

        local est_sz=16
        [[ "$q_output" == "vm" ]] && est_sz=32
        local est_gb
        est_gb="$(avb_single_build_req_gb "$q_output" "$est_sz" "qcow2" "$q_prof")"
        total_req_gb=$(( total_req_gb + est_gb ))
        local b_script
        b_script="$(resolve_builder_script "$q_distro" "$q_output")"

        queue_scripts+=("$b_script")
        queue_outputs+=("$q_output")
        queue_labels+=("${q_distro}-${q_output}-${q_prof}")
        queue_args+=("--arch=x86_64 --profile=${q_prof} --kernel=${q_kern}${desk_arg}")

        ui_info "Queued #${idx}: ${q_distro}/${q_output} (${q_prof}, ${q_kern}, ${q_desk}). Estimated space: ${total_req_gb} GB / ${avail_gb} GB free."
        if (( total_req_gb >= avail_gb )); then
            ui_warn "Estimated space (${total_req_gb} GB) reached available space (${avail_gb} GB); stopping queue."
            break
        fi
        if ! ui_confirm "Add another build to the GNU screen queue?" n; then
            break
        fi
        idx=$(( idx + 1 ))
    done

    local out_csv
    out_csv="$(IFS=,; echo "${queue_outputs[*]}")"
    install_host_deps "$out_csv" 1

    if ! avb_screen_available; then
        ui_err "GNU screen could not be found/installed. Install 'screen' and retry."
        exit 1
    fi

    local date_tag
    date_tag="$(TZ="UTC" date +"%y%m%d-%H%M%S")"
    local i sess log_f run_id
    for (( i=0; i<${#queue_scripts[@]}; i++ )); do
        run_id="q$((i + 1))-${date_tag}"
        sess="avb-${queue_labels[$i]}-${run_id}"
        log_f="${HOME}/avb-logs/${sess}.log"
        local -a raw_opts=()
        read -ra raw_opts <<< "${queue_args[$i]}"
        avb_launch_screen_session "$sess" "$log_f" \
            env LAUNCHED_FROM_START_HERE=1 AVB_IN_SCREEN=1 AVB_FORCE_NONINTERACTIVE_RUN=1 \
            NO_CONFIRM=1 ADVANCED_MODE="${ADVANCE_REQUESTED}" \
            AVB_RUN_ID="$run_id" AVB_PACMAN_CACHE_SUFFIX="$run_id" \
            "$SCRIPT_DIR/scripts/${queue_scripts[$i]}" "${raw_opts[@]}" -
        ui_ok "Launched screen session: ${sess} (log: ${log_f})"
    done

    echo
    ui_info "List active screen sessions: screen -ls"
    ui_info "Attach to a session:        screen -r <session-name>"
    exit 0
}

# -- Interface & multi-build check ------------------------------------
if [[ "$GENERATE_CONFIG" -eq 0 ]]; then
    resolve_ui_mode
    export AVB_UI_MODE
else
    export AVB_UI_MODE="${AVB_UI_MODE:-cli}"
fi
avb_apply_tui_theme "${BUILD_DISTRO:-arch}"

if [[ "$MULTI_BUILD_REQUESTED" -eq 1 ]]; then
    run_multi_build_wizard
fi

# -- Distro selection -------------------------------------------------
if [[ -z "$BUILD_DISTRO" ]]; then
    if prompts_enabled; then
        pick_distro_interactive
        BUILD_DISTRO="$UI_REPLY"
    else
        ui_info "No TTY and no --distro given: defaulting to 'arch'."
        BUILD_DISTRO="arch"
    fi
fi
avb_apply_tui_theme "$BUILD_DISTRO"

# -- Output type selection --------------------------------------------
if [[ -z "$BUILD_OUTPUT" ]]; then
    if prompts_enabled; then
        pick_output_interactive
        BUILD_OUTPUT="$UI_REPLY"
    else
        ui_info "No TTY and no --output given: defaulting to 'iso'."
        BUILD_OUTPUT="iso"
    fi
fi

# Interactive execution mode offer
if [[ "$GENERATE_CONFIG" -eq 0 && "$SCREEN_SET" -eq 0 && -z "${STY:-}" ]] && prompts_enabled; then
    ws_check_path="${ARCHISO_BUILDER_WORKSPACE:-${AVB_WORKSPACE:-/var/cache/archiso-builder}}"
    [[ "$ADVANCE_REQUESTED" -eq 1 && -z "${ARCHISO_BUILDER_WORKSPACE:-}" ]] && ws_check_path="${HOME}/avb-workspace"
    est_sz=16
    [[ "$BUILD_OUTPUT" == "vm" ]] && est_sz=32
    single_est_gb="$(avb_single_build_req_gb "$BUILD_OUTPUT" "$est_sz" "qcow2")"
    avail_gb="$(avb_available_gb "$ws_check_path")"
    multi_req_gb=$(( single_est_gb * 2 ))

    if avb_screen_available; then
        if (( avail_gb >= multi_req_gb )); then
            ui_menu "Execution mode (${avail_gb} GB free)" \
                "2x storage available (${multi_req_gb} GB needed for multi-build):" "foreground" \
                "foreground" "Run single build in this terminal" \
                "screen"     "Run single build detached in GNU screen" \
                "multi"      "Launch multiple concurrent builds via GNU screen"
            case "$UI_REPLY" in
                screen) SCREEN_WANT=1 ;;
                multi)  run_multi_build_wizard ;;
            esac
        else
            ui_info "Free space: ${avail_gb} GB (multi-build requires 2x = ${multi_req_gb} GB; multi-build option hidden)."
            if ui_confirm "Run this build detached in GNU screen so you can keep working?" n; then
                SCREEN_WANT=1
            fi
        fi
    fi
fi

BUILD_SCRIPT="$(resolve_builder_script "$BUILD_DISTRO" "$BUILD_OUTPUT")"
ui_ok "Selected: ${BUILD_DISTRO} / ${BUILD_OUTPUT} (scripts/${BUILD_SCRIPT})"

if [[ "$GENERATE_CONFIG" -eq 0 ]]; then
    install_host_deps "$BUILD_OUTPUT" "$SCREEN_WANT"
fi

SUDO_KEEPALIVE_PID=""
cleanup_sudo_keepalive() {
    if [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill -0 "$SUDO_KEEPALIVE_PID" 2>/dev/null; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    SUDO_KEEPALIVE_PID=""
    avb_cleanup_dialogrc
}

trap avb_cleanup_dialogrc EXIT

if [[ "$GENERATE_CONFIG" -eq 0 && "$SCREEN_WANT" -eq 0 ]] && [[ "$(id -u)" -ne 0 ]]; then
    ui_info "Requesting sudo credentials (kept alive for the entire build) ..."
    if ! sudo -v 2>/dev/null; then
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
    trap cleanup_sudo_keepalive EXIT
fi

export LAUNCHED_FROM_START_HERE=1
[[ "$ADVANCE_REQUESTED" -eq 1 ]] && export ADVANCED_MODE=1
[[ "$SCREEN_WANT" -eq 1 ]] && PASS_ARGS+=("--screen")

"$SCRIPT_DIR/scripts/${BUILD_SCRIPT}" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
