#!/bin/bash
# Disk image builders (vm, removable) shared across Vanilla Arch & CachyOS.
# Outputs are strictly compressed with xz -9e -T0 (.img.xz + .qcow2.xz / .vdi.xz / .vmdk.xz / .vhdx.xz).

HOST_CMD=(setup_host pacstrap_base run_chroot build_disk_image)
CHROOT_CMD=(chroot_prepare install_pkg finish_up)

OUTPUT_FILES=()
IMG_LOOP_DEV=""
IMG_MOUNT_DIR=""

function disk_image_default_size_gb() {
    if is_tiny_profile; then
        echo 8
    elif [[ "$AVB_IMAGE_KIND" == "removable" ]]; then
        echo 16
    else
        echo 32
    fi
}

function disk_image_min_size_gb() {
    if is_tiny_profile; then
        echo 4
    elif [[ "$AVB_IMAGE_KIND" == "removable" ]]; then
        echo 8
    else
        echo 10
    fi
}

function disk_image_default_firmware() {
    if [[ "$AVB_IMAGE_KIND" == "removable" ]]; then
        echo "hybrid"
    else
        echo "uefi"
    fi
}

function disk_image_host_help() {
    local distro_name="Arch Linux (Vanilla)"
    [[ "$AVB_DISTRO" == "cachyos" ]] && distro_name="CachyOS"
    local kind_desc="VM disk image (.img.xz + .qcow2.xz/.vdi.xz/.vmdk.xz/.vhdx.xz)"
    [[ "$AVB_IMAGE_KIND" == "removable" ]] && kind_desc="removable-media disk image (.img.xz for USB/SD/CF)"

    echo "$0 - Build a ready-to-use ${distro_name} ${kind_desc}."
    echo
    echo "USAGE"
    echo "  $0 [options] [start_cmd] [-] [end_cmd]"
    echo
    echo "STAGE COMMANDS"
    echo "  setup_host        Install host build tools and prepare workspace"
    echo "  pacstrap_base     Bootstrap minimal Arch base via pacstrap"
    echo "  run_chroot        Install kernel, DE/WM/Gaming/Tiny stack, paru, hooks"
    echo "  build_disk_image  Create GPT disk image, install GRUB, compress outputs with xz -9e -T0"
    echo "  Supported commands: ${HOST_CMD[*]}"
    echo
    print_common_help_options
    local def_fw def_sz min_sz
    def_fw="$(disk_image_default_firmware)"
    def_sz="$(disk_image_default_size_gb)"
    min_sz="$(disk_image_min_size_gb)"
    echo
    echo "DISK IMAGE OPTIONS"
    printf '  %-40s %s\n' "--firmware=uefi|hybrid" "Boot firmware (default: ${def_fw})"
    printf '  %-40s %s\n' "--root-fs=ext4|btrfs|xfs" "Root filesystem (default: ext4)"
    printf '  %-40s %s\n' "--alloc-tool=truncate|fallocate|dd" "Raw .img allocation method (default: truncate)"
    printf '  %-40s %s\n' "--disk-size=8|16|32|64|<GB>" "Disk size in GB (default: ${def_sz}; min: ${min_sz})"
    printf '  %-40s %s\n' "--user-mode=build|deploy" "build = bake user; deploy = first-boot console wizard"
    printf '  %-40s %s\n' "--username=NAME / --password=PASS" "Credentials for --user-mode=build"
    printf '  %-40s %s\n' "--fullname=NAME / --hostname=NAME" "GECOS full name and hostname"
    printf '  %-40s %s\n' "--shell=bash|zsh|fish" "Default user login shell (default: bash)"
    if [[ "$AVB_IMAGE_KIND" == "vm" ]]; then
        printf '  %-40s %s\n' "--formats=qcow2,vdi,vmdk,vhdx|all|none" "VM export formats compressed to .xz (default: qcow2)"
    fi
}

function disk_image_resolve_options() {
    local def_fw def_sz min_sz
    def_fw="$(disk_image_default_firmware)"
    def_sz="$(disk_image_default_size_gb)"
    min_sz="$(disk_image_min_size_gb)"

    if [[ -n "${TARGET_FIRMWARE:-}" ]]; then
        export TARGET_FIRMWARE="${TARGET_FIRMWARE,,}"
        case "$TARGET_FIRMWARE" in
            bios|legacy) export TARGET_FIRMWARE="hybrid" ;;
            uefi-only)   export TARGET_FIRMWARE="uefi" ;;
        esac
    elif prompts_enabled; then
        if [[ "$AVB_IMAGE_KIND" == "removable" ]]; then
            ui_menu "Firmware / boot mode" "Select boot target for removable media:" "hybrid" \
                "hybrid" "BIOS + UEFI on one disk (1 MiB bios_grub + 512 MB ESP)" \
                "uefi"   "UEFI-only (GPT + 512 MB ESP)"
        else
            ui_menu "Firmware / boot mode" "Select boot target:" "uefi" \
                "uefi"   "UEFI-only (GPT + 512 MB ESP)" \
                "hybrid" "BIOS + UEFI on one disk (1 MiB bios_grub + 512 MB ESP)"
        fi
        export TARGET_FIRMWARE="$UI_REPLY"
    else
        export TARGET_FIRMWARE="$def_fw"
    fi

    if [[ -z "${TARGET_ROOT_FS:-}" ]]; then
        if prompts_enabled && ! is_tiny_profile; then
            ui_menu "Root Filesystem" "Choose root (/) filesystem for the disk image:" "ext4" \
                "ext4"  "Standard Linux journaling filesystem (recommended)" \
                "btrfs" "Btrfs with openSUSE-style @/@home/@snapshots + Snapper" \
                "xfs"   "High-performance XFS filesystem"
            export TARGET_ROOT_FS="$UI_REPLY"
        else
            export TARGET_ROOT_FS="ext4"
        fi
    fi
    export TARGET_ROOT_FS="${TARGET_ROOT_FS,,}"

    if [[ -z "${TARGET_DISK_SIZE_GB:-}" ]]; then
        if prompts_enabled; then
            ui_menu "Disk image size" "Layout: 512 MB ESP + swap + root:" "$def_sz" \
                "8"      "8 GB  (2 GB swap)" \
                "16"     "16 GB (4 GB swap)" \
                "32"     "32 GB (4 GB swap)" \
                "64"     "64 GB (4 GB swap)" \
                "custom" "Enter custom size in GB (minimum ${min_sz})"
            if [[ "$UI_REPLY" == "custom" ]]; then
                while true; do
                    ui_input "Custom disk size" "Size in GB (minimum ${min_sz})" "$def_sz"
                    if [[ "$UI_REPLY" =~ ^[0-9]+$ ]] && (( UI_REPLY >= min_sz )); then
                        export TARGET_DISK_SIZE_GB="$UI_REPLY"
                        break
                    fi
                    ui_warn "Enter a whole number of GB >= ${min_sz}."
                done
            else
                export TARGET_DISK_SIZE_GB="$UI_REPLY"
            fi
        else
            export TARGET_DISK_SIZE_GB="$def_sz"
        fi
    fi

    if [[ -n "${TARGET_IMG_ALLOC:-}" ]]; then
        export TARGET_IMG_ALLOC="${TARGET_IMG_ALLOC,,}"
        case "$TARGET_IMG_ALLOC" in
            sparse)               export TARGET_IMG_ALLOC="truncate" ;;
            prealloc|preallocate) export TARGET_IMG_ALLOC="fallocate" ;;
        esac
    elif prompts_enabled; then
        ui_menu "Image allocation tool" "How the raw .img file is created before xz compression:" "truncate" \
            "truncate"  "Sparse file (instant; allocates blocks on write)" \
            "fallocate" "Preallocated extents" \
            "dd"        "Zero-written via dd"
        export TARGET_IMG_ALLOC="$UI_REPLY"
    else
        export TARGET_IMG_ALLOC="truncate"
    fi
}

function validate_vm_formats() {
    local fmt list="${1:-}"
    [[ "$list" == "none" ]] && return 0
    [[ -z "$list" ]] && return 1
    for fmt in ${list//,/ }; do
        case "$fmt" in
            qcow2|vdi|vmdk|vhdx) ;;
            *) return 1 ;;
        esac
    done
    return 0
}

function _disk_valid_username() {
    local u="$1"
    [[ "$u" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || return 1
    case "$u" in
        root|daemon|bin|sys|sync|games|man|lp|mail|news|uucp|proxy|nobody|systemd-*|dbus)
            return 1
            ;;
    esac
    return 0
}

function disk_image_resolve_credentials() {
    if [[ -z "${TARGET_USER_MODE:-}" ]]; then
        if prompts_enabled; then
            local def_um="build"
            [[ "$AVB_IMAGE_KIND" == "removable" ]] && def_um="deploy"
            ui_menu "User account" "Choose when user credentials are created:" "$def_um" \
                "build"  "Build-time (bake username & password into the image)" \
                "deploy" "First-boot console wizard on tty1 at initial startup"
            export TARGET_USER_MODE="$UI_REPLY"
        else
            export TARGET_USER_MODE="deploy"
        fi
    fi
    export TARGET_USER_MODE="${TARGET_USER_MODE,,}"

    if [[ -z "${TARGET_SHELL:-}" ]]; then
        if prompts_enabled && [[ "$TARGET_USER_MODE" == "build" ]] && ! is_tiny_profile; then
            ui_menu "User Login Shell" "Choose default shell for ${TARGET_USERNAME:-new user}:" "bash" \
                "bash" "GNU Bash (Arch default)" \
                "zsh"  "Zsh with grml-zsh-config" \
                "fish" "Fish friendly interactive shell"
            export TARGET_SHELL="$UI_REPLY"
        else
            export TARGET_SHELL="bash"
        fi
    fi
    export TARGET_SHELL="${TARGET_SHELL,,}"

    if [[ "$TARGET_USER_MODE" == "build" ]] && [[ -z "${TARGET_USERNAME:-}" || -z "${TARGET_USER_PASSWORD:-}" ]]; then
        if prompts_enabled; then
            ui_heading "Build-time credentials"
            local u
            while true; do
                ui_input "Username" "Username (lowercase letters, digits, '-' and '_'; not 'root')" ""
                u="$UI_REPLY"
                if _disk_valid_username "$u"; then
                    export TARGET_USERNAME="$u"
                    break
                fi
                ui_warn "Invalid or reserved username '$u'."
            done
            if [[ -z "${TARGET_USER_FULLNAME:-}" ]]; then
                ui_input "Full name" "Full name (optional)" ""
                export TARGET_USER_FULLNAME="$UI_REPLY"
            fi
            ui_password "Password" "Password for ${TARGET_USERNAME}"
            export TARGET_USER_PASSWORD="$UI_REPLY"
            if [[ -z "${TARGET_HOSTNAME:-}" ]]; then
                local def_host="archlinux"
                [[ "$AVB_DISTRO" == "cachyos" ]] && def_host="cachyos"
                ui_input "Hostname" "Hostname" "$def_host"
                export TARGET_HOSTNAME="$UI_REPLY"
            fi
        else
            ui_err "TARGET_USER_MODE=build requires TARGET_USERNAME and TARGET_USER_PASSWORD for non-interactive runs."
            exit 1
        fi
    fi

    if [[ "$AVB_IMAGE_KIND" == "vm" ]]; then
        if [[ -n "${TARGET_VM_FORMATS:-}" ]]; then
            export TARGET_VM_FORMATS="${TARGET_VM_FORMATS,,}"
            if [[ "$TARGET_VM_FORMATS" == "all" ]]; then
                export TARGET_VM_FORMATS="qcow2,vdi,vmdk,vhdx"
            fi
        elif prompts_enabled; then
            while true; do
                ui_input "VM export formats" "Formats (qcow2,vdi,vmdk,vhdx / all / none — compressed with xz)" "qcow2"
                local raw="${UI_REPLY,,}"
                [[ "$raw" == "all" ]] && raw="qcow2,vdi,vmdk,vhdx"
                if validate_vm_formats "$raw"; then
                    export TARGET_VM_FORMATS="$raw"
                    break
                fi
                ui_warn "Invalid format list '$raw'."
            done
        else
            export TARGET_VM_FORMATS="qcow2"
        fi
    fi
}

function disk_image_check_settings() {
    local min_sz def_fw def_sz
    min_sz="$(disk_image_min_size_gb)"
    def_fw="$(disk_image_default_firmware)"
    def_sz="$(disk_image_default_size_gb)"

    case "${TARGET_FIRMWARE:-$def_fw}" in
        uefi|hybrid) ;;
        *) ui_err "TARGET_FIRMWARE must be uefi or hybrid (got: '${TARGET_FIRMWARE:-}')."; exit 1 ;;
    esac
    case "${TARGET_ROOT_FS:-ext4}" in
        ext4|btrfs|xfs) ;;
        *) ui_err "TARGET_ROOT_FS must be ext4, btrfs, or xfs (got: '${TARGET_ROOT_FS:-}')."; exit 1 ;;
    esac
    case "${TARGET_IMG_ALLOC:-truncate}" in
        truncate|fallocate|dd) ;;
        *) ui_err "TARGET_IMG_ALLOC must be truncate, fallocate, or dd (got: '${TARGET_IMG_ALLOC:-}')."; exit 1 ;;
    esac
    if [[ ! "${TARGET_DISK_SIZE_GB:-$def_sz}" =~ ^[0-9]+$ ]] || (( ${TARGET_DISK_SIZE_GB:-$def_sz} < min_sz )); then
        ui_err "TARGET_DISK_SIZE_GB must be an integer >= ${min_sz} (got: '${TARGET_DISK_SIZE_GB:-}')."
        exit 1
    fi
    case "${TARGET_USER_MODE:-deploy}" in
        build|deploy) ;;
        *) ui_err "TARGET_USER_MODE must be build or deploy (got: '${TARGET_USER_MODE:-}')."; exit 1 ;;
    esac
    case "${TARGET_SHELL:-bash}" in
        bash|zsh|fish) ;;
        *) ui_err "TARGET_SHELL must be bash, zsh, or fish (got: '${TARGET_SHELL:-}')."; exit 1 ;;
    esac
    if [[ "${TARGET_USER_MODE:-deploy}" == "build" && -n "${TARGET_USERNAME:-}" ]] && \
       ! _disk_valid_username "${TARGET_USERNAME}"; then
        ui_err "TARGET_USERNAME must be a valid non-system Linux username (got: '${TARGET_USERNAME}')."
        exit 1
    fi
    if [[ "$AVB_IMAGE_KIND" == "vm" ]] && ! validate_vm_formats "${TARGET_VM_FORMATS:-qcow2}"; then
        ui_err "TARGET_VM_FORMATS must be 'all', 'none', or comma-separated qcow2,vdi,vmdk,vhdx."
        exit 1
    fi
}

function disk_image_print_summary_fields() {
    local _fw="${TARGET_FIRMWARE:-$(disk_image_default_firmware)}"
    ui_kv "Firmware"         "$_fw ($([[ "$_fw" == "hybrid" ]] && echo 'BIOS + UEFI' || echo 'UEFI-only'))"
    ui_kv "Root filesystem"  "${TARGET_ROOT_FS:-ext4}$([[ "${TARGET_ROOT_FS:-ext4}" == "btrfs" && "${TARGET_BTRFS_SNAPSHOTS:-1}" == "1" ]] && echo ' (openSUSE-style @ subvolumes + Snapper)')"
    ui_kv "Network stack"    "${TARGET_NETWORK_STACK:-network-manager}"
    ui_kv "Disk size"        "${TARGET_DISK_SIZE_GB:-$(disk_image_default_size_gb)} GB (compressed to .img.xz with xz -9e -T0)"
    if [[ "${TARGET_USER_MODE:-deploy}" == "build" ]]; then
        ui_kv "User account" "baked at build time (${TARGET_USERNAME:-?}, shell=${TARGET_SHELL:-bash})"
    else
        ui_kv "User account" "first-boot console wizard"
    fi
    if [[ "$AVB_IMAGE_KIND" == "vm" ]]; then
        ui_kv "VM exports"   "raw .img.xz + ${TARGET_VM_FORMATS:-qcow2} (.xz)"
    fi
}

function install_pkg() {
    echo "=====> running install_pkg (kind=${AVB_IMAGE_KIND}, kernel=${TARGET_KERNEL_PACKAGE:-linux}) ..."

    local -a base_disk_pkgs=(
        mkinitcpio
        arch-install-scripts
        grub
        efibootmgr
        dosfstools
        e2fsprogs
        btrfs-progs
        xfsprogs
        gptfdisk
        parted
        sudo
    )

    if ! is_tiny_profile; then
        base_disk_pkgs+=(f2fs-tools ntfs-3g pciutils usbutils)
        if [[ "${TARGET_TINY_FIRMWARE:-full}" == "full" ]]; then
            base_disk_pkgs+=(linux-firmware intel-ucode amd-ucode)
        fi
    elif [[ "${TARGET_TINY_FIRMWARE:-none}" == "full" ]]; then
        base_disk_pkgs+=(linux-firmware intel-ucode amd-ucode)
    fi

    if [[ "${TARGET_SHELL:-bash}" == "fish" ]]; then
        base_disk_pkgs+=(fish)
    elif [[ "${TARGET_SHELL:-bash}" == "zsh" ]]; then
        base_disk_pkgs+=(zsh grml-zsh-config)
    fi

    if [[ "${TARGET_NETWORK_STACK:-network-manager}" == "network-manager" ]]; then
        base_disk_pkgs+=(networkmanager iwd systemd-resolvconf)
    else
        base_disk_pkgs+=(iwd systemd-resolvconf)
    fi

    pacman -S --noconfirm --needed "${base_disk_pkgs[@]}"
    echo "=====> installing kernel package: ${TARGET_KERNEL_PACKAGE}"
    pacman -S --noconfirm --needed "${TARGET_KERNEL_PACKAGE}"

    if [[ "${TARGET_NETWORK_STACK:-networkd}" == "networkd" ]]; then
        install -d /etc/systemd/network
        cat <<'EOF' > /etc/systemd/network/20-wired.network
[Match]
Name=en* eth*

[Network]
DHCP=yes
IPv6AcceptRA=yes
EOF
        systemctl enable systemd-networkd.service systemd-resolved.service >/dev/null 2>&1 || true
    fi

    customize_image
    run_chroot_hooks

    configure_locale_and_keyboard
    configure_network_manager_conf
}

function detach_image_loop() {
    sync || true
    if [[ -n "${IMG_MOUNT_DIR:-}" ]]; then
        local _mp
        for _mp in "$IMG_MOUNT_DIR/dev/pts" "$IMG_MOUNT_DIR/dev/shm" "$IMG_MOUNT_DIR/dev" \
                   "$IMG_MOUNT_DIR/proc" "$IMG_MOUNT_DIR/sys" "$IMG_MOUNT_DIR/run" \
                   "$IMG_MOUNT_DIR/boot/efi" "$IMG_MOUNT_DIR/.snapshots" \
                   "$IMG_MOUNT_DIR/var/log" "$IMG_MOUNT_DIR/var/cache" \
                   "$IMG_MOUNT_DIR/home" "$IMG_MOUNT_DIR"; do
            if mountpoint -q "$_mp" 2>/dev/null; then
                host_priv umount "$_mp" 2>/dev/null || host_priv umount -l "$_mp" 2>/dev/null || true
            fi
        done
    fi
    if [[ -n "${IMG_LOOP_DEV:-}" ]]; then
        command -v udevadm &>/dev/null && { host_priv udevadm settle 2>/dev/null || true; }
        host_priv losetup -d "$IMG_LOOP_DEV" 2>/dev/null || true
    fi
    IMG_LOOP_DEV=""
    IMG_MOUNT_DIR=""
}

function in_target() {
    host_priv chroot "$IMG_MOUNT_DIR" /usr/bin/env LC_ALL=C.UTF-8 HOME=/root "$@"
}

function create_baked_user() {
    echo "=====> creating user '${TARGET_USERNAME}' inside the image ..."
    local shell_bin="/bin/bash"
    case "${TARGET_SHELL:-bash}" in
        zsh)  [[ -x "$IMG_MOUNT_DIR/usr/bin/zsh" ]] && shell_bin="/usr/bin/zsh" ;;
        fish) [[ -x "$IMG_MOUNT_DIR/usr/bin/fish" ]] && shell_bin="/usr/bin/fish" ;;
    esac
    in_target useradd -m -s "$shell_bin" -c "${TARGET_USER_FULLNAME:-$TARGET_USERNAME}" "$TARGET_USERNAME"
    local grp
    for grp in wheel adm audio video storage optical network lp; do
        if in_target getent group "$grp" >/dev/null 2>&1; then
            in_target usermod -aG "$grp" "$TARGET_USERNAME"
        fi
    done
    printf '%s:%s\n' "$TARGET_USERNAME" "$TARGET_USER_PASSWORD" | in_target chpasswd
    host_priv install -d "$IMG_MOUNT_DIR/etc/sudoers.d"
    host_priv tee "$IMG_MOUNT_DIR/etc/sudoers.d/10-wheel" >/dev/null <<'EOF'
%wheel ALL=(ALL:ALL) ALL
EOF
    host_priv chmod 0440 "$IMG_MOUNT_DIR/etc/sudoers.d/10-wheel"
}

function install_firstboot_user_wizard() {
    echo "=====> installing first-boot user wizard on tty1 ..."
    host_priv install -d "$IMG_MOUNT_DIR/usr/local/sbin" "$IMG_MOUNT_DIR/etc/systemd/system" "$IMG_MOUNT_DIR/etc/sudoers.d"
    host_priv tee "$IMG_MOUNT_DIR/usr/local/sbin/avb-firstboot-setup" >/dev/null <<'WIZARD_EOF'
#!/bin/bash
set -u
echo
echo "=================================================================="
echo "  Welcome! Create your user account for this Arch system."
echo "=================================================================="
echo
username=""
while true; do
    read -r -p "Username: " username
    if [[ ! "$username" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
        echo "Invalid username (lowercase letters, digits, '-' and '_')."
        continue
    fi
    if id "$username" &>/dev/null; then
        echo "User '$username' already exists -- pick another name."
        continue
    fi
    break
done
read -r -p "Full name (optional): " fullname
while true; do
    read -r -s -p "Password: " pw1; echo
    read -r -s -p "Confirm password: " pw2; echo
    [[ -n "$pw1" && "$pw1" == "$pw2" ]] && break
    echo "Passwords are empty or do not match -- try again."
done
while true; do
    read -r -p "Hostname [$(cat /etc/hostname)]: " newhost
    [[ -z "$newhost" ]] && break
    if [[ "$newhost" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then
        break
    fi
    echo "Invalid hostname."
done
shell_bin="/bin/bash"
for cand in /usr/bin/zsh /usr/bin/fish /bin/bash; do
    if [ -x "$cand" ]; then
        read -r -p "Login shell [bash/zsh/fish, default bash]: " sh_pick
        case "${sh_pick,,}" in
            zsh)  [ -x /usr/bin/zsh ] && shell_bin="/usr/bin/zsh" ;;
            fish) [ -x /usr/bin/fish ] && shell_bin="/usr/bin/fish" ;;
        esac
        break
    fi
done
useradd -m -s "$shell_bin" -c "${fullname:-$username}" "$username"
for grp in wheel adm audio video storage optical network lp; do
    getent group "$grp" >/dev/null && usermod -aG "$grp" "$username"
done
printf '%s:%s\n' "$username" "$pw1" | chpasswd
printf '%%wheel ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/10-wheel
chmod 0440 /etc/sudoers.d/10-wheel
if [[ -n "$newhost" ]]; then
    echo "$newhost" > /etc/hostname
    sed -i "s/^127\.0\.1\.1.*/127.0.1.1 ${newhost}/" /etc/hosts || true
    hostname "$newhost" 2>/dev/null || true
fi
rm -f /var/lib/avb-firstboot-pending
echo
echo "User '$username' created. Continuing boot ..."
sleep 1
exit 0
WIZARD_EOF
    host_priv chmod 0755 "$IMG_MOUNT_DIR/usr/local/sbin/avb-firstboot-setup"

    host_priv tee "$IMG_MOUNT_DIR/etc/systemd/system/avb-firstboot-setup.service" >/dev/null <<'UNIT_EOF'
[Unit]
Description=First-boot user account wizard
ConditionPathExists=/var/lib/avb-firstboot-pending
After=systemd-user-sessions.service
Before=getty@tty1.service display-manager.service

[Service]
Type=oneshot
RemainAfterExit=yes
StandardInput=tty
StandardOutput=tty
StandardError=tty
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
ExecStart=/usr/local/sbin/avb-firstboot-setup

[Install]
WantedBy=multi-user.target
UNIT_EOF
    host_priv touch "$IMG_MOUNT_DIR/var/lib/avb-firstboot-pending"
    in_target systemctl enable avb-firstboot-setup.service
}

function install_removable_growroot_service() {
    echo "=====> installing first-boot root partition auto-expander ..."
    host_priv install -d "$IMG_MOUNT_DIR/usr/local/sbin" "$IMG_MOUNT_DIR/etc/systemd/system"
    host_priv tee "$IMG_MOUNT_DIR/usr/local/sbin/avb-growroot" >/dev/null <<'GROW_EOF'
#!/usr/bin/env bash
set -euo pipefail
root_src="$(findmnt -no SOURCE /)"
root_dev="${root_src%%[*}"
part_num="$(lsblk -no PARTN "$root_dev" 2>/dev/null || true)"
disk_pk="$(lsblk -no PKNAME "$root_dev" 2>/dev/null || true)"
if [[ -n "$disk_pk" && -n "$part_num" ]]; then
    parted -s "/dev/${disk_pk}" resizepart "$part_num" 100% >/dev/null 2>&1 || true
    partprobe "/dev/${disk_pk}" >/dev/null 2>&1 || true
fi
fstype="$(findmnt -no FSTYPE /)"
case "$fstype" in
    ext4)  resize2fs "$root_dev" >/dev/null 2>&1 || true ;;
    btrfs) btrfs filesystem resize max / >/dev/null 2>&1 || true ;;
    xfs)   xfs_growfs / >/dev/null 2>&1 || true ;;
esac
rm -f /var/lib/avb-growroot-pending
GROW_EOF
    host_priv chmod 0755 "$IMG_MOUNT_DIR/usr/local/sbin/avb-growroot"

    host_priv tee "$IMG_MOUNT_DIR/etc/systemd/system/avb-growroot.service" >/dev/null <<'UNIT_EOF'
[Unit]
Description=Grow root partition and filesystem on first boot
ConditionPathExists=/var/lib/avb-growroot-pending
DefaultDependencies=no
After=local-fs.target
Before=systemd-user-sessions.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/avb-growroot

[Install]
WantedBy=multi-user.target
UNIT_EOF
    host_priv touch "$IMG_MOUNT_DIR/var/lib/avb-growroot-pending"
    in_target systemctl enable avb-growroot.service
}

function write_output_hashes() {
    local file="$1"
    echo "=====> writing SHA-1 and SHA-256 for ${file##*/} ..."
    (
        cd "$OUTPUT_DIR" || exit 1
        sha1sum "${file##*/}" | host_priv tee "${file##*/}.sha1" >/dev/null
        sha256sum "${file##*/}" | host_priv tee "${file##*/}.sha256" >/dev/null
    )
    OUTPUT_FILES+=("$file" "$file.sha1" "$file.sha256")
}

function compress_artifact_xz() {
    local src="$1"
    local dest="${src}.xz"
    echo "=====> compressing ${src##*/} -> ${dest##*/} (xz -9e -T0) ..."
    host_priv rm -f "$dest"
    host_priv xz -9e -T0 -f "$src"
    write_output_hashes "$dest"
}

function fix_disk_output_ownership() {
    local owner=""
    if [[ "$(id -u)" -eq 0 ]]; then
        if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
            owner="$SUDO_USER"
        fi
    else
        owner="$(id -un)"
    fi
    [[ -z "$owner" ]] && return 0
    local f
    for f in "${OUTPUT_FILES[@]}"; do
        [[ -e "$f" ]] && host_priv chown "$owner" "$f" 2>/dev/null || true
    done
}

function export_vm_images() {
    local raw="$1"
    local formats="${TARGET_VM_FORMATS:-qcow2}"
    if [[ "$formats" == "none" ]]; then
        echo "=====> VM exports: none requested (raw .img.xz only)"
        return 0
    fi
    local fmt out
    for fmt in ${formats//,/ }; do
        case "$fmt" in
            qcow2|vdi|vmdk|vhdx)
                out="${OUTPUT_DIR}/${TARGET_NAME}.${fmt}"
                echo "=====> exporting ${fmt^^}: ${out##*/}"
                host_priv qemu-img convert -f raw -O "$fmt" "$raw" "$out"
                compress_artifact_xz "$out"
                ;;
            *)
                ui_warn "Unknown VM export format '$fmt' -- skipping."
                ;;
        esac
    done
}

function setup_opensuse_btrfs_layout() {
    local p_root="$1"
    echo "=====> Creating openSUSE-style Btrfs subvolumes (@, @home, @snapshots, @var_log, @var_cache) ..."
    local tmp_btrfs="$WORKSPACE_DIR/btrfs_top"
    host_priv mkdir -p "$tmp_btrfs"
    host_priv mount "$p_root" "$tmp_btrfs"
    host_priv btrfs subvolume create "$tmp_btrfs/@"
    host_priv btrfs subvolume create "$tmp_btrfs/@home"
    host_priv btrfs subvolume create "$tmp_btrfs/@snapshots"
    host_priv btrfs subvolume create "$tmp_btrfs/@var_log"
    host_priv btrfs subvolume create "$tmp_btrfs/@var_cache"
    host_priv chattr +C "$tmp_btrfs/@var_log" "$tmp_btrfs/@var_cache" 2>/dev/null || true
    host_priv umount "$tmp_btrfs"
    host_priv rmdir "$tmp_btrfs"

    host_priv mkdir -p "$IMG_MOUNT_DIR"
    host_priv mount -o "subvol=@,compress=zstd:1,noatime" "$p_root" "$IMG_MOUNT_DIR"
    host_priv mkdir -p "$IMG_MOUNT_DIR/home" "$IMG_MOUNT_DIR/.snapshots" "$IMG_MOUNT_DIR/var/log" "$IMG_MOUNT_DIR/var/cache"
    host_priv mount -o "subvol=@home,compress=zstd:1,noatime" "$p_root" "$IMG_MOUNT_DIR/home"
    host_priv mount -o "subvol=@snapshots,compress=zstd:1,noatime" "$p_root" "$IMG_MOUNT_DIR/.snapshots"
    host_priv mount -o "subvol=@var_log,noatime" "$p_root" "$IMG_MOUNT_DIR/var/log"
    host_priv mount -o "subvol=@var_cache,noatime" "$p_root" "$IMG_MOUNT_DIR/var/cache"
}

function build_disk_image() {
    echo "=====> running build_disk_image (kind=${AVB_IMAGE_KIND}, root_fs=${TARGET_ROOT_FS:-ext4}) ..."

    unmount_package_cache || true
    chroot_exit_teardown || true
    local def_sz def_fw
    def_sz="$(disk_image_default_size_gb)"
    def_fw="$(disk_image_default_firmware)"
    local size_gb="${TARGET_DISK_SIZE_GB:-$def_sz}"
    local firmware="${TARGET_FIRMWARE:-$def_fw}"
    local root_fs="${TARGET_ROOT_FS:-ext4}"
    local esp_mib=512
    local swap_mib=4096
    if (( size_gb < 8 )); then
        swap_mib=1024
    elif [[ "$AVB_IMAGE_KIND" == "removable" ]] && (( size_gb < 16 )); then
        swap_mib=2048
    fi

    local img_path="$WORKSPACE_DIR/$TARGET_NAME.img"
    IMG_MOUNT_DIR="$WORKSPACE_DIR/imgroot"
    OUTPUT_FILES=()
    detach_image_loop || true

    ensure_workspace_root
    host_priv rm -f "$img_path"

    local alloc="${TARGET_IMG_ALLOC:-truncate}"
    echo "=====> allocating ${size_gb} GB image (tool: ${alloc}): $img_path"
    case "$alloc" in
        truncate)  host_priv truncate -s "${size_gb}G" "$img_path" ;;
        fallocate) host_priv fallocate -l "${size_gb}G" "$img_path" ;;
        dd)        host_priv dd if=/dev/zero of="$img_path" bs=1M count="$((size_gb * 1024))" status=progress ;;
    esac

    IMG_LOOP_DEV="$(host_priv losetup --show -f -P "$img_path")"
    echo "=====> loop device: $IMG_LOOP_DEV"

    local p_esp p_swap p_root
    if [[ "$firmware" == "uefi" ]]; then
        host_priv parted -s "$IMG_LOOP_DEV" \
            mklabel gpt \
            mkpart ESP fat32 1MiB "$((1 + esp_mib))MiB" \
            set 1 esp on \
            mkpart swap linux-swap "$((1 + esp_mib))MiB" "$((1 + esp_mib + swap_mib))MiB" \
            mkpart root "$root_fs" "$((1 + esp_mib + swap_mib))MiB" 100%
        p_esp="${IMG_LOOP_DEV}p1"
        p_swap="${IMG_LOOP_DEV}p2"
        p_root="${IMG_LOOP_DEV}p3"
    else
        host_priv parted -s "$IMG_LOOP_DEV" \
            mklabel gpt \
            mkpart biosboot 1MiB 2MiB \
            set 1 bios_grub on \
            mkpart ESP fat32 2MiB "$((2 + esp_mib))MiB" \
            set 2 esp on \
            mkpart swap linux-swap "$((2 + esp_mib))MiB" "$((2 + esp_mib + swap_mib))MiB" \
            mkpart root "$root_fs" "$((2 + esp_mib + swap_mib))MiB" 100%
        p_esp="${IMG_LOOP_DEV}p2"
        p_swap="${IMG_LOOP_DEV}p3"
        p_root="${IMG_LOOP_DEV}p4"
    fi
    host_priv partprobe "$IMG_LOOP_DEV" 2>/dev/null || true
    command -v udevadm &>/dev/null && { host_priv udevadm settle 2>/dev/null || true; }
    local _part_try
    for _part_try in 1 2 3 4 5 6 7 8 9 10; do
        if [[ -b "$p_esp" && -b "$p_swap" && -b "$p_root" ]]; then
            break
        fi
        host_priv partprobe "$IMG_LOOP_DEV" 2>/dev/null || true
        sleep 0.3
    done
    if [[ ! -b "$p_esp" || ! -b "$p_swap" || ! -b "$p_root" ]]; then
        ui_err "Loop partition devices (${p_esp}, ${p_swap}, ${p_root}) did not appear after partitioning ${IMG_LOOP_DEV}."
        exit 1
    fi

    echo "=====> creating filesystems (ESP ${esp_mib} MB, swap $((swap_mib / 1024)) GB, root=${root_fs}) ..."
    host_priv mkfs.vfat -F 32 -n ESP "$p_esp"
    host_priv mkswap -L swap "$p_swap"
    case "$root_fs" in
        ext4)  host_priv mkfs.ext4 -q -L root "$p_root" ;;
        btrfs) host_priv mkfs.btrfs -f -L root "$p_root" >/dev/null ;;
        xfs)   host_priv mkfs.xfs -f -L root "$p_root" >/dev/null ;;
    esac

    if [[ "$root_fs" == "btrfs" && "${TARGET_BTRFS_SNAPSHOTS:-1}" == "1" ]]; then
        setup_opensuse_btrfs_layout "$p_root"
    else
        host_priv mkdir -p "$IMG_MOUNT_DIR"
        host_priv mount "$p_root" "$IMG_MOUNT_DIR"
    fi
    host_priv mkdir -p "$IMG_MOUNT_DIR/boot/efi"
    host_priv mount "$p_esp" "$IMG_MOUNT_DIR/boot/efi"

    echo "=====> copying root filesystem into image ..."
    host_priv rsync -aHAX \
        --exclude=/root/build.sh \
        --exclude=/root/lib \
        --exclude=/root/hooks \
        --exclude='/var/cache/pacman/pkg/*' \
        --exclude='/var/lib/pacman/sync/*' \
        "$WORKSPACE_CHROOT/" "$IMG_MOUNT_DIR/"

    # Generate UUID-based /etc/fstab using official Arch genfstab
    host_priv swapon "$p_swap" 2>/dev/null || true
    host_priv genfstab -U "$IMG_MOUNT_DIR" | host_priv tee "$IMG_MOUNT_DIR/etc/fstab" >/dev/null
    host_priv swapoff "$p_swap" 2>/dev/null || true

    local def_host="archlinux"
    [[ "$AVB_DISTRO" == "cachyos" ]] && def_host="cachyos"
    local img_hostname="${TARGET_HOSTNAME:-$def_host}"
    echo "$img_hostname" | host_priv tee "$IMG_MOUNT_DIR/etc/hostname" >/dev/null
    host_priv tee "$IMG_MOUNT_DIR/etc/hosts" >/dev/null <<EOF
127.0.0.1 localhost
::1       localhost
127.0.1.1 ${img_hostname}.localdomain ${img_hostname}
EOF

    host_priv ln -sf /run/systemd/resolve/stub-resolv.conf "$IMG_MOUNT_DIR/etc/resolv.conf"

    host_priv mkdir -p "$IMG_MOUNT_DIR"/{dev,dev/pts,dev/shm,proc,sys,run}
    host_priv mount --bind /dev "$IMG_MOUNT_DIR/dev"
    host_priv mount --make-private "$IMG_MOUNT_DIR/dev"
    host_priv mount -t devpts -o mode=0620,gid=5,nosuid,noexec devpts "$IMG_MOUNT_DIR/dev/pts"
    host_priv mount -t tmpfs -o mode=1777,nosuid,nodev shm "$IMG_MOUNT_DIR/dev/shm"
    host_priv mount -t proc -o nosuid,noexec,nodev proc "$IMG_MOUNT_DIR/proc"
    host_priv mount -t sysfs -o nosuid,noexec,nodev sys "$IMG_MOUNT_DIR/sys"
    host_priv mount --bind /run "$IMG_MOUNT_DIR/run"
    host_priv mount --make-private "$IMG_MOUNT_DIR/run"

    if [[ "${TARGET_NETWORK_STACK:-networkd}" == "networkd" ]]; then
        in_target systemctl enable systemd-networkd.service systemd-resolved.service >/dev/null 2>&1 || true
    fi

    if [[ "$AVB_IMAGE_KIND" == "removable" ]]; then
        install_removable_growroot_service
        host_priv install -d "$IMG_MOUNT_DIR/etc/default/grub.d"
        host_priv tee "$IMG_MOUNT_DIR/etc/default/grub.d/50-removable.cfg" >/dev/null <<'EOF'
GRUB_TIMEOUT=3
GRUB_TIMEOUT_STYLE=menu
EOF
    fi

    # Configure openSUSE-style Snapper + grub-btrfs inside Btrfs image
    if [[ "$root_fs" == "btrfs" && "${TARGET_BTRFS_SNAPSHOTS:-1}" == "1" ]] && in_target pacman -Qq snapper >/dev/null 2>&1; then
        echo "=====> Configuring Snapper & grub-btrfs on Btrfs root ..."
        if mountpoint -q "$IMG_MOUNT_DIR/.snapshots" 2>/dev/null; then
            host_priv umount "$IMG_MOUNT_DIR/.snapshots" 2>/dev/null || host_priv umount -l "$IMG_MOUNT_DIR/.snapshots" 2>/dev/null || true
        fi
        host_priv rmdir "$IMG_MOUNT_DIR/.snapshots" 2>/dev/null || true
        in_target snapper --no-dbus -c root create-config / || true
        in_target btrfs subvolume delete /.snapshots 2>/dev/null || true
        host_priv mkdir -p "$IMG_MOUNT_DIR/.snapshots"
        host_priv mount -o "subvol=@snapshots,compress=zstd:1,noatime" "$p_root" "$IMG_MOUNT_DIR/.snapshots"
        if [[ -f "$IMG_MOUNT_DIR/etc/snapper/configs/root" ]]; then
            host_priv sed -i \
                -e 's/^ALLOW_GROUPS=.*/ALLOW_GROUPS="wheel"/' \
                -e 's/^TIMELINE_CREATE=.*/TIMELINE_CREATE="no"/' \
                -e 's/^NUMBER_LIMIT=.*/NUMBER_LIMIT="10"/' \
                -e 's/^NUMBER_LIMIT_IMPORTANT=.*/NUMBER_LIMIT_IMPORTANT="5"/' \
                "$IMG_MOUNT_DIR/etc/snapper/configs/root"
        fi
        if [[ -f "$IMG_MOUNT_DIR/usr/lib/initcpio/install/grub-btrfs-overlayfs" ]] && \
           ! grep -q 'grub-btrfs-overlayfs' "$IMG_MOUNT_DIR/etc/mkinitcpio.conf"; then
            host_priv sed -i 's/\(HOOKS=(.*fsck\)/\1 grub-btrfs-overlayfs/' "$IMG_MOUNT_DIR/etc/mkinitcpio.conf"
        fi
        in_target systemctl enable grub-btrfsd.service >/dev/null 2>&1 || true
    fi

    echo "=====> generating initramfs (mkinitcpio -P) and installing GRUB (firmware=${firmware}) ..."
    in_target mkinitcpio -P

    local boot_id="ArchLinux"
    [[ "$AVB_DISTRO" == "cachyos" ]] && boot_id="CachyOS"

    if [[ "$firmware" == "hybrid" ]]; then
        in_target grub-install --target=i386-pc --recheck "$IMG_LOOP_DEV"
    fi
    in_target grub-install --target=x86_64-efi --efi-directory=/boot/efi \
        --bootloader-id="$boot_id" --recheck --no-nvram
    in_target grub-install --target=x86_64-efi --efi-directory=/boot/efi \
        --bootloader-id="$boot_id" --removable --recheck --no-nvram
    in_target grub-mkconfig -o /boot/grub/grub.cfg

    if [[ "${TARGET_USER_MODE:-deploy}" == "build" ]]; then
        create_baked_user
    else
        install_firstboot_user_wizard
    fi

    detach_image_loop

    ensure_output_dir
    if [[ "$AVB_IMAGE_KIND" == "vm" ]]; then
        export_vm_images "$img_path"
    fi

    local raw_dest="$OUTPUT_DIR/$TARGET_NAME.img"
    echo "=====> moving raw image to $raw_dest for strict xz compression ..."
    host_priv mv "$img_path" "$raw_dest"
    compress_artifact_xz "$raw_dest"

    fix_disk_output_ownership
    if [[ "${ADVANCED_MODE:-0}" != "1" ]]; then clean_workspace; fi
}

function disk_image_print_build_result() {
    local xz_path="${OUTPUT_DIR:-?}/${TARGET_NAME:-image}.img.xz"
    ui_heading "Build complete"
    if [[ -f "$xz_path" ]]; then
        local size=""
        size="$(du -h --apparent-size "$xz_path" 2>/dev/null | awk '{print $1}')"
        ui_kv "Image (xz)" "$xz_path"
        ui_kv "Size"       "${size:-unknown}"
        if [[ -f "$xz_path.sha1" ]]; then ui_kv "SHA1" "$(awk '{print $1}' "$xz_path.sha1")"; fi
        if [[ -f "$xz_path.sha256" ]]; then ui_kv "SHA256" "$(awk '{print $1}' "$xz_path.sha256")"; fi
    fi
    if [[ "$AVB_IMAGE_KIND" == "vm" ]]; then
        local fmt out
        for fmt in ${TARGET_VM_FORMATS//,/ }; do
            [[ "$fmt" == "none" ]] && continue
            out="${OUTPUT_DIR:-?}/${TARGET_NAME:-image}.${fmt}.xz"
            if [[ -f "$out" ]]; then ui_kv "Export ($fmt.xz)" "$out"; fi
        done
    fi
    echo
    echo "  Next steps:"
    echo "    Decompress before flashing/attaching:  xz -d <artifact>.xz"
    if [[ "$AVB_IMAGE_KIND" == "removable" ]]; then
        echo "    Flash directly:  xzcat ${xz_path} | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync"
    fi
    echo
}
