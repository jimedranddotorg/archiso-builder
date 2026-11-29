#!/bin/bash
# Live ISO build stages for Arch Linux & CachyOS:
# install_pkg, build_image, build_iso, and help/summary.

HOST_CMD=(setup_host pacstrap_base run_chroot build_iso)
CHROOT_CMD=(chroot_prepare install_pkg build_image finish_up)

function iso_check_settings() {
    local requested_installer="${TARGET_INSTALLER:-}"
    if is_cli_like_profile; then
        export TARGET_INSTALLER="cli"
    else
        export TARGET_INSTALLER="${requested_installer:-calamares}"
        case "${TARGET_INSTALLER}" in
            calamares|cli) ;;
            *)
                ui_err "TARGET_INSTALLER must be calamares or cli (got: '${TARGET_INSTALLER}')."
                exit 1
                ;;
        esac
    fi
}

function iso_host_help() {
    local desc="Arch Linux (Vanilla)"
    [[ "$AVB_DISTRO" == "cachyos" ]] && desc="CachyOS"
    echo "$0 - Build a bootable ${desc} live ISO image (x86_64 GRUB BIOS+UEFI hybrid)."
    echo
    echo "USAGE"
    echo "  $0 [options] [start_cmd] [-] [end_cmd]"
    echo
    echo "STAGE COMMANDS"
    echo "  setup_host     Install host build tools and prepare workspace"
    echo "  pacstrap_base  Bootstrap minimal Arch base via pacstrap"
    echo "  run_chroot     Install kernel, DE/WM/Gaming/Tiny stack, paru, Calamares + install-system"
    echo "  build_iso      Pack airootfs (zstd/xz/erofs) and build hybrid ISO via xorriso + SHA-1/SHA-256"
    echo "  Supported commands: ${HOST_CMD[*]}"
    echo
    print_common_help_options
    echo
    echo "ISO OPTIONS"
    printf '  %-40s %s\n' "--comp=zstd|xz|erofs" "Live rootfs compression (default: zstd; xz on tiny)"
    printf '  %-40s %s\n' "--installer=calamares|cli" "Calamares GUI + CLI installers (desktop/gaming) or CLI-only"
    printf '  %-40s %s\n' "GRUB_LIVEBOOT_LABEL=TEXT" "Live boot menu entry label"
    echo
    echo "OUTPUT"
    echo "  <output-dir>/<name>.iso (+ .sha1, .sha256)"
    echo "  Default <name>: $([[ "$AVB_DISTRO" == "cachyos" ]] && echo cachyos || echo archlinux)-<YYYY.MM.DD>-<flavor>-x86_64"
}

function apply_calamares_custom_config() {
    if [[ "$AVB_DISTRO" == "cachyos" ]]; then
        echo "=====> Calamares: keeping official CachyOS Calamares configuration from package"
        install -d /etc/calamares
        if [[ ! -f /etc/calamares/settings.conf && -f /usr/share/calamares/settings.conf ]]; then
            cp -a /usr/share/calamares/settings.conf /etc/calamares/settings.conf
        fi
        return 0
    fi

    echo "=====> installing Arch Linux Calamares configuration ..."
    if [[ ! -d /root/calamares-config ]] || [[ ! -f /root/calamares-config/settings.conf ]]; then
        >&2 echo "Internal error: Calamares config missing in /root/calamares-config."
        exit 1
    fi
    install -d /etc/calamares/modules
    cp -a /root/calamares-config/settings.conf /etc/calamares/settings.conf
    cp -a /root/calamares-config/modules/. /etc/calamares/modules/

    # Match unpackfs source path & fs type to the ISO compression mode (sfs vs erofs)
    if [[ "${TARGET_ISO_COMP:-zstd}" == "erofs" ]]; then
        cat <<'EOF' > /etc/calamares/modules/unpackfs.conf
# Unpack EROFS root image from live Arch ISO (/run/archiso/bootmnt).
---
unpack:
  - source: "/run/archiso/bootmnt/arch/x86_64/airootfs.erofs"
    sourcefs: "erofs"
    destination: ""
EOF
    else
        cat <<'EOF' > /etc/calamares/modules/unpackfs.conf
# Unpack SquashFS root image from live Arch ISO (/run/archiso/bootmnt).
---
unpack:
  - source: "/run/archiso/bootmnt/arch/x86_64/airootfs.sfs"
    sourcefs: "squashfs"
    destination: ""
EOF
    fi

    if [[ -f "/root/calamares-config/branding/arch/branding.desc" ]]; then
        install -d "/etc/calamares/branding/arch"
        cp -a "/root/calamares-config/branding/arch/." "/etc/calamares/branding/arch/"
        sed -e "s|@VERSION@|${ISO_VERSION_DATE}|g" \
            -e "s|@CODENAME@|rolling|g" \
            "/root/calamares-config/branding/arch/branding.desc" \
            > "/etc/calamares/branding/arch/branding.desc"
    fi
}

function install_cli_installer_into_live() {
    if [[ -f /root/install-system ]]; then
        echo "=====> installing CLI installer to /usr/local/bin/install-system"
        install -m 0755 /root/install-system /usr/local/bin/install-system
    else
        echo "  WARN  /root/install-system was not copied into chroot; skipping." >&2
    fi

    if ! is_tiny_profile; then
        install -d /etc/profile.d
        cat <<'EOF' > /etc/profile.d/99-avb-live-cli.sh
if [ -t 1 ] && { [ -d /run/archiso/bootmnt ] || grep -qw 'archisobasedir=' /proc/cmdline 2>/dev/null; }; then
    printf '\n  Arch Live Session Ready. Install to disk with:\n'
    printf '    sudo install-system   (Guided 7-step TUI/CLI offline installer)\n'
    printf '    archinstall           (Official Arch Linux guided installer)\n\n'
fi
EOF
    fi

    if ! is_cli_like_profile; then
        install -d /usr/share/applications /etc/skel/Desktop
        local term_cmd="x-terminal-emulator"
        if command -v konsole >/dev/null 2>&1; then term_cmd="konsole -e"
        elif command -v gnome-console >/dev/null 2>&1; then term_cmd="kgx -e"
        elif command -v cosmic-term >/dev/null 2>&1; then term_cmd="cosmic-term -e"
        elif command -v xfce4-terminal >/dev/null 2>&1; then term_cmd="xfce4-terminal -e"
        elif command -v kitty >/dev/null 2>&1; then term_cmd="kitty"
        elif command -v foot >/dev/null 2>&1; then term_cmd="foot"
        elif command -v alacritty >/dev/null 2>&1; then term_cmd="alacritty -e"
        else term_cmd="xterm -e"
        fi

        local label_os="Arch Linux"
        [[ "$AVB_DISTRO" == "cachyos" ]] && label_os="CachyOS"

        cat <<EOF > /usr/share/applications/install-system.desktop
[Desktop Entry]
Type=Application
Name=Install ${label_os} (CLI/TUI)
Comment=Install ${label_os} to disk using the Unofficial CLI/TUI Installer
Exec=${term_cmd} sudo /usr/local/bin/install-system
Icon=system-software-install
Terminal=false
Categories=System;
EOF
        cp -f /usr/share/applications/install-system.desktop /etc/skel/Desktop/install-system.desktop
        chmod 0755 /etc/skel/Desktop/install-system.desktop

        if [[ "${TARGET_INSTALLER:-calamares}" == "calamares" ]] && command -v calamares >/dev/null 2>&1; then
            cat <<EOF > /usr/share/applications/calamares-install.desktop
[Desktop Entry]
Type=Application
Name=Install ${label_os} (Calamares)
Comment=Graphical System Installer
Exec=pkexec calamares
Icon=calamares
Terminal=false
Categories=System;
EOF
            cp -f /usr/share/applications/calamares-install.desktop /etc/skel/Desktop/calamares-install.desktop
            chmod 0755 /etc/skel/Desktop/calamares-install.desktop
        fi
    fi
}

function configure_live_autologin() {
    if is_cli_like_profile; then
        echo "=====> Live CLI autologin: configuring tty1 root autologin"
        install -d /etc/systemd/system/getty@tty1.service.d
        cat <<'EOF' > /etc/systemd/system/getty@tty1.service.d/autologin.conf
[Service]
ExecStart=
ExecStart=-/usr/bin/agetty --noreset --noclear --autologin root - ${TERM}
EOF
        return 0
    fi

    local live_user="arch"
    [[ "$AVB_DISTRO" == "cachyos" ]] && live_user="cachyos"

    echo "=====> Live Desktop user: creating '${live_user}' with passwordless wheel sudo"
    if ! id "$live_user" >/dev/null 2>&1; then
        useradd -m -s /bin/bash -G wheel,audio,video,storage,optical,network,lp,adm -c "Live Session User" "$live_user"
        passwd -d "$live_user" >/dev/null 2>&1 || true
    fi
    install -d /etc/sudoers.d
    cat <<'EOF' > /etc/sudoers.d/90-avb-live-wheel
%wheel ALL=(ALL:ALL) NOPASSWD: ALL
EOF
    chmod 0440 /etc/sudoers.d/90-avb-live-wheel

    # Copy skel shortcuts into live user's home
    if [[ -d /etc/skel/Desktop ]]; then
        install -d "/home/${live_user}/Desktop"
        cp -af /etc/skel/Desktop/. "/home/${live_user}/Desktop/"
        chown -R "${live_user}:${live_user}" "/home/${live_user}/Desktop"
    fi

    # Configure display manager autologin for the live session
    local dm="${TARGET_DISPLAY_MANAGER:-auto}"
    [[ "$dm" == "auto" ]] && dm="$(resolve_default_dm_for_desktop "${TARGET_DESKTOP:-kde-plasma}")"
    local session_name="plasma"
    case "${TARGET_DESKTOP:-kde-plasma}" in
        kde-plasma) session_name="plasma" ;;
        gnome)      session_name="gnome" ;;
        cosmic)     session_name="cosmic" ;;
        xfce)       session_name="xfce" ;;
        cinnamon)   session_name="cinnamon" ;;
        budgie)     session_name="budgie-desktop" ;;
        mate)       session_name="mate" ;;
        lxqt)       session_name="lxqt" ;;
        lxde)       session_name="LXDE" ;;
        hyprland)   session_name="hyprland" ;;
        sway)       session_name="sway" ;;
        niri)       session_name="niri" ;;
        i3)         session_name="i3" ;;
        openbox)    session_name="openbox" ;;
    esac
    if is_gaming_profile; then
        session_name="gamescope-session"
    fi

    case "$dm" in
        sddm)
            install -d /etc/sddm.conf.d
            cat <<EOF > /etc/sddm.conf.d/90-avb-live-autologin.conf
[Autologin]
User=${live_user}
Session=${session_name}
EOF
            ;;
        gdm)
            install -d /etc/gdm
            cat <<EOF > /etc/gdm/custom.conf
[daemon]
AutomaticLoginEnable=True
AutomaticLogin=${live_user}
EOF
            ;;
        lightdm)
            install -d /etc/lightdm/lightdm.conf.d
            cat <<EOF > /etc/lightdm/lightdm.conf.d/90-avb-live-autologin.conf
[Seat:*]
autologin-user=${live_user}
autologin-user-timeout=0
user-session=${session_name}
EOF
            ;;
        cosmic-greeter)
            install -d /etc/greetd
            if [[ -f /etc/greetd/cosmic-greeter.toml ]] && ! grep -q '^\[initial_session\]' /etc/greetd/cosmic-greeter.toml; then
                cat <<EOF >> /etc/greetd/cosmic-greeter.toml

[initial_session]
command = "cosmic-session"
user = "${live_user}"
EOF
            fi
            ;;
        greetd)
            install -d /etc/greetd
            cat <<EOF > /etc/greetd/config.toml
[terminal]
vt = 1

[initial_session]
command = "${session_name}"
user = "${live_user}"
EOF
            ;;
    esac
}

function install_pkg() {
    echo "=====> running install_pkg (profile=${TARGET_IMAGE_PROFILE:-desktop}, kernel=${TARGET_KERNEL_PACKAGE:-linux}) ..."

    local -a live_pkgs=(
        mkinitcpio
        mkinitcpio-archiso
        pv
        archinstall
        arch-install-scripts
        grub
        efibootmgr
        dosfstools
        mtools
        squashfs-tools
        gptfdisk
        parted
        rsync
        edk2-shell
        memtest86+
        memtest86+-efi
    )

    if ! is_tiny_profile; then
        live_pkgs+=(
            mkinitcpio-nfs-utils
            nbd
            erofs-utils
            btrfs-progs
            xfsprogs
            f2fs-tools
            ntfs-3g
            lvm2
            cryptsetup
            dialog
            libnewt
            e2fsprogs
            dmidecode
            pciutils
            usbutils
        )
        if [[ "${TARGET_TINY_FIRMWARE:-full}" == "full" ]]; then
            live_pkgs+=(linux-firmware sof-firmware intel-ucode amd-ucode)
        fi
    else
        live_pkgs+=(e2fsprogs dialog libnewt)
        if [[ "${TARGET_TINY_FIRMWARE:-none}" == "full" ]]; then
            live_pkgs+=(linux-firmware intel-ucode amd-ucode)
        fi
    fi

    if ! is_cli_like_profile; then
        live_pkgs+=(gparted)
    fi

    # Networking
    if is_cli_like_profile; then
        if [[ "${TARGET_NETWORK_STACK:-networkd}" == "network-manager" ]]; then
            live_pkgs+=(networkmanager iwd)
        else
            live_pkgs+=(iwd systemd-resolvconf)
        fi
    else
        live_pkgs+=(networkmanager iwd systemd-resolvconf)
    fi

    pacman -S --noconfirm --needed "${live_pkgs[@]}"

    echo "=====> installing kernel package: ${TARGET_KERNEL_PACKAGE}"
    pacman -S --noconfirm --needed "${TARGET_KERNEL_PACKAGE}"

    if is_cli_like_profile && [[ "${TARGET_NETWORK_STACK:-networkd}" == "networkd" ]]; then
        install -d /etc/systemd/network
        cat <<'EOF' > /etc/systemd/network/20-wired.network
[Match]
Name=en* eth*

[Network]
DHCP=yes
IPv6AcceptRA=yes
EOF
        cat <<'EOF' > /etc/systemd/network/25-wireless.network
[Match]
Name=wl*

[Network]
DHCP=yes
IPv6AcceptRA=yes
EOF
        systemctl enable systemd-networkd.service systemd-resolved.service iwd.service >/dev/null 2>&1 || true
    elif pacman -Qq iwd >/dev/null 2>&1 && pacman -Qq networkmanager >/dev/null 2>&1; then
        systemctl enable NetworkManager.service >/dev/null 2>&1 || true
    fi

    if ! is_cli_like_profile && [[ "${TARGET_INSTALLER:-calamares}" == "calamares" ]]; then
        echo "=====> live installer: Calamares"
        local cal_pkg="cachyos-calamares-qt6-grub"
        if [[ "$AVB_DISTRO" == "cachyos" ]]; then
            if is_gaming_profile; then
                cal_pkg="cachyos-calamares-deckify"
            else
                cal_pkg="cachyos-calamares"
            fi
        fi
        if pacman -Si "$cal_pkg" >/dev/null 2>&1; then
            pacman -S --noconfirm --needed "$cal_pkg"
            apply_calamares_custom_config
        else
            echo "  WARN  Calamares package '${cal_pkg}' unavailable; falling back to CLI install-system + archinstall." >&2
        fi
    fi

    customize_image
    install_cli_installer_into_live
    configure_live_autologin
    run_chroot_hooks

    configure_locale_and_keyboard
    configure_network_manager_conf
}

function build_image() {
    echo "=====> running build_image (arch=${TARGET_ARCH:-x86_64}) ..."

    local arch="${TARGET_ARCH:-x86_64}"
    local install_dir="arch"
    local iso_uuid
    iso_uuid="$(TZ=UTC date +"%Y-%m-%d-%H-%M-%S-00")"

    rm -rf /image
    mkdir -p "/image/${install_dir}/boot/${arch}" "/image/boot/grub" "/image/boot/memtest86+" "/image/EFI/BOOT"

    # Configure live mkinitcpio-archiso hooks
    install -d /etc/mkinitcpio.conf.d
    if is_tiny_profile; then
        cat <<'EOF' > /etc/mkinitcpio.conf.d/archiso.conf
HOOKS=(base udev modconf kms archiso archiso_loop_mnt block filesystems keyboard)
COMPRESSION="xz"
COMPRESSION_OPTIONS=(-9e)
EOF
    else
        cat <<'EOF' > /etc/mkinitcpio.conf.d/archiso.conf
HOOKS=(base udev microcode modconf kms archiso archiso_loop_mnt archiso_pxe_common archiso_pxe_nbd archiso_pxe_http archiso_pxe_nfs block filesystems keyboard)
COMPRESSION="zstd"
EOF
    fi

    # Detect installed kernel version & pkgbase from /usr/lib/modules
    local mod_dir="" kver="" pkgbase=""
    for mod_dir in /usr/lib/modules/*; do
        [[ -d "$mod_dir" && -f "${mod_dir}/vmlinuz" ]] || continue
        kver="${mod_dir##*/}"
        if [[ -f "${mod_dir}/pkgbase" ]]; then
            pkgbase="$(<"${mod_dir}/pkgbase")"
        else
            pkgbase="${TARGET_KERNEL_PACKAGE:-linux}"
        fi
        break
    done
    if [[ -z "$kver" || -z "$pkgbase" ]]; then
        >&2 echo "ERROR: Could not locate installed kernel in /usr/lib/modules/*."
        exit 1
    fi

    local vmlinuz_iso="/image/${install_dir}/boot/${arch}/vmlinuz-${pkgbase}"
    local initrd_iso="/image/${install_dir}/boot/${arch}/initramfs-${pkgbase}.img"

    cp -f "/usr/lib/modules/${kver}/vmlinuz" "$vmlinuz_iso"
    echo "=====> generating live archiso initramfs (${pkgbase}, kver=${kver}) ..."
    mkinitcpio -k "$kver" -g "$initrd_iso"

    # External microcode images (when present in /boot)
    local ucode_line=""
    for ucode in intel-ucode.img amd-ucode.img; do
        if [[ -f "/boot/${ucode}" ]]; then
            cp -f "/boot/${ucode}" "/image/${install_dir}/boot/${ucode}"
            ucode_line="${ucode_line} /${install_dir}/boot/${ucode}"
        fi
    done

    # Memtest86+ & EDK2 UEFI shell from official packages
    if [[ -f /boot/memtest86+/memtest.bin ]]; then
        cp -f /boot/memtest86+/memtest.bin /image/boot/memtest86+/memtest
    fi
    if [[ -f /boot/memtest86+/memtest86x64.efi ]]; then
        cp -f /boot/memtest86+/memtest86x64.efi /image/boot/memtest86+/memtest86x64.efi
    fi
    local _sh
    for _sh in /usr/share/edk2-shell/x64/Shell_Full.efi /usr/share/edk2-shell/x64/Shell.efi; do
        if [[ -f "$_sh" ]]; then
            cp -f "$_sh" /image/shellx64.efi
            break
        fi
    done

    # Version, package list & search UUID marker (official archiso convention)
    printf '%s\n' "${ISO_VERSION_DATE}" > "/image/${install_dir}/version"
    pacman -Q > "/image/${install_dir}/pkglist.${arch}.txt"
    : > "/image/boot/${iso_uuid}.uuid"

    local extra_kparams="cow_spacesize=4G"
    if [[ "${TARGET_SECURITY:-none}" == "apparmor" ]]; then
        extra_kparams="${extra_kparams} lsm=landlock,lockdown,yama,integrity,apparmor,bpf"
    fi

    local live_params="archisobasedir=${install_dir} archisosearchuuid=${iso_uuid} ${extra_kparams} quiet"
    local toram_entry=""
    if is_tiny_profile; then
        toram_entry="$(cat <<TORAM_EOF

menuentry "${GRUB_LIVEBOOT_LABEL} (Tiny Core RAM Mode — copytoram)" --class arch --class gnu-linux --class gnu --class os {
    set gfxpayload=keep
    linux /${install_dir}/boot/${arch}/vmlinuz-${pkgbase} archisobasedir=${install_dir} archisosearchuuid=${iso_uuid} copytoram=y ${extra_kparams} quiet
    initrd${ucode_line} /${install_dir}/boot/${arch}/initramfs-${pkgbase}.img
}
TORAM_EOF
)"
    else
        toram_entry="$(cat <<TORAM_EOF

menuentry "${GRUB_LIVEBOOT_LABEL} (Copy to RAM / copytoram)" --class arch --class gnu-linux --class gnu --class os {
    set gfxpayload=keep
    linux /${install_dir}/boot/${arch}/vmlinuz-${pkgbase} archisobasedir=${install_dir} archisosearchuuid=${iso_uuid} copytoram=y ${extra_kparams} quiet
    initrd${ucode_line} /${install_dir}/boot/${arch}/initramfs-${pkgbase}.img
}
TORAM_EOF
)"
    fi

    cat <<EOF > /image/boot/grub/grub.cfg
insmod part_gpt
insmod part_msdos
insmod fat
insmod iso9660
insmod all_video
insmod font
if loadfont /boot/grub/fonts/unicode.pf2 ; then
    set gfxmode="auto"
    terminal_input console
    terminal_output console
fi

set default="0"
set timeout=15
set timeout_style=menu

menuentry "${GRUB_LIVEBOOT_LABEL}" --class arch --class gnu-linux --class gnu --class os {
    set gfxpayload=keep
    linux /${install_dir}/boot/${arch}/vmlinuz-${pkgbase} ${live_params}
    initrd${ucode_line} /${install_dir}/boot/${arch}/initramfs-${pkgbase}.img
}
${toram_entry}

if [ "\${grub_platform}" = "efi" -a -f "/boot/memtest86+/memtest86x64.efi" ]; then
    menuentry "Run Memtest86+ (RAM test - UEFI)" {
        set gfxpayload=800x600,1024x768
        linux /boot/memtest86+/memtest86x64.efi
    }
elif [ "\${grub_platform}" = "pc" -a -f "/boot/memtest86+/memtest" ]; then
    menuentry "Run Memtest86+ (RAM test - BIOS)" {
        set gfxpayload=800x600,1024x768
        linux /boot/memtest86+/memtest
    }
fi

if [ "\${grub_platform}" = "efi" ]; then
    if [ -f "/shellx64.efi" ]; then
        menuentry "UEFI Shell" {
            chainloader /shellx64.efi
        }
    fi
    menuentry "UEFI Firmware Settings" {
        fwsetup
    }
fi

menuentry "System shutdown" {
    halt
}

menuentry "System restart" {
    reboot
}
EOF

    cat <<EOF > /image/boot/grub/loopback.cfg
search --no-floppy --set=archiso_img_dev --file "\${iso_path}"
probe --set archiso_img_dev_uuid --fs-uuid "\${archiso_img_dev}"

set default="0"
set timeout=15

menuentry "${GRUB_LIVEBOOT_LABEL} (Loopback)" {
    set gfxpayload=keep
    linux /${install_dir}/boot/${arch}/vmlinuz-${pkgbase} archisobasedir=${install_dir} img_dev=UUID=\${archiso_img_dev_uuid} img_loop="\${iso_path}" ${extra_kparams} quiet
    initrd${ucode_line} /${install_dir}/boot/${arch}/initramfs-${pkgbase}.img
}
EOF

    if [[ -f /usr/share/grub/unicode.pf2 ]]; then
        install -d /image/boot/grub/fonts
        cp -f /usr/share/grub/unicode.pf2 /image/boot/grub/fonts/unicode.pf2
    fi

    # Embedded GRUB bootstrap cfg that discovers the ISO via /boot/${iso_uuid}.uuid
    local grub_embed_cfg="/tmp/grub-embed.cfg"
    cat <<EOF > "$grub_embed_cfg"
if ! [ -d "\$cmdpath" ]; then
    if regexp --set=1:archiso_bootdevice '^\(([^)]+)\)\/?[Ee][Ff][Ii]\/[Bb][Oo][Oo][Tt]\/?$' "\${cmdpath}"; then
        set cmdpath="(\${archiso_bootdevice})/EFI/BOOT"
        set ARCHISO_HINT="\${archiso_bootdevice}"
    fi
fi
if [ -z "\${ARCHISO_HINT}" ]; then
    regexp --set=1:ARCHISO_HINT '^\(([^)]+)\)' "\${cmdpath}"
fi
if search --no-floppy --set=archiso_device --file '/boot/${iso_uuid}.uuid' --hint "\${ARCHISO_HINT}"; then
    set ARCHISO_HINT="\${archiso_device}"
else
    search --no-floppy --set=archiso_device --file '/boot/${iso_uuid}.uuid'
    set ARCHISO_HINT="\${archiso_device}"
fi
if [ -e "(\${ARCHISO_HINT})/boot/grub/grub.cfg" ]; then
    export ARCHISO_HINT
    set root="\${ARCHISO_HINT}"
    configfile "(\${ARCHISO_HINT})/boot/grub/grub.cfg"
else
    echo "File '(\${ARCHISO_HINT})/boot/grub/grub.cfg' not found!"
fi
EOF

    local -a grubmodules=(
        all_video at_keyboard boot btrfs cat chain configfile echo efifwsetup efinet
        exfat ext2 f2fs fat font gfxmenu gfxterm gzio halt iso9660 jpeg keylayouts
        linux loadenv loopback lsefi lsefimmap minicmd normal ntfs ntfscomp part_apple
        part_gpt part_msdos png read reboot regexp search search_fs_file search_fs_uuid
        search_label serial sleep tpm udf usb video xfs zstd
    )

    grub-mkstandalone -O x86_64-efi \
        --modules="${grubmodules[*]}" \
        --locales="en@quot" \
        --themes="" \
        --disable-shim-lock \
        -o /image/EFI/BOOT/BOOTX64.EFI \
        "boot/grub/grub.cfg=${grub_embed_cfg}"

    # Create FAT efiboot.img for El Torito UEFI boot
    local efiboot_kib
    efiboot_kib="$(du -bcs /image/EFI /image/shellx64.efi 2>/dev/null \
        | awk 'function ceil(x){return int(x)+(x>int(x))} END {print ceil(($1/1024 + 8192)/1024)*1024}')"
    (( efiboot_kib < 12288 )) && efiboot_kib=12288
    rm -f /image/boot/grub/efiboot.img
    mkfs.fat -C -n ARCHISO_EFI /image/boot/grub/efiboot.img "$efiboot_kib" >/dev/null
    mcopy -s -i /image/boot/grub/efiboot.img /image/EFI '::/'
    if [[ -f /image/shellx64.efi ]]; then
        mcopy -i /image/boot/grub/efiboot.img /image/shellx64.efi '::/'
    fi

    # Create BIOS El Torito + MBR core image using GRUB (--themes="" keeps core.img well under 0x78000)
    grub-mkstandalone \
        --format=i386-pc \
        --output=/image/boot/grub/core.img \
        --install-modules="linux16 linux normal iso9660 biosdisk memdisk part_gpt part_msdos fat ext2 search search_fs_file search_fs_uuid search_label regexp echo halt reboot tar ls all_video font gfxterm png" \
        --modules="linux16 linux normal iso9660 biosdisk part_gpt part_msdos search search_fs_file regexp" \
        --locales="" \
        --fonts="" \
        --themes="" \
        "boot/grub/grub.cfg=${grub_embed_cfg}"
    cat /usr/lib/grub/i386-pc/cdboot.img /image/boot/grub/core.img > /image/boot/grub/bios.img
    rm -f "$grub_embed_cfg"
}

function write_iso_hashes() {
    echo "=====> writing SHA-1 and SHA-256 ..."
    (
        cd "$OUTPUT_DIR" || exit 1
        sha1sum "$TARGET_NAME.iso" | host_priv tee "$TARGET_NAME.iso.sha1" >/dev/null
        sha256sum "$TARGET_NAME.iso" | host_priv tee "$TARGET_NAME.iso.sha256" >/dev/null
    )
}

function fix_iso_output_ownership() {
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
    for f in "$OUTPUT_DIR/$TARGET_NAME.iso" \
             "$OUTPUT_DIR/$TARGET_NAME.iso.sha1" \
             "$OUTPUT_DIR/$TARGET_NAME.iso.sha256"; do
        [[ -e "$f" ]] && host_priv chown "$owner" "$f" 2>/dev/null || true
    done
}

function build_iso() {
    echo "=====> running build_iso (arch=${TARGET_ARCH:-x86_64}, comp=${TARGET_ISO_COMP:-zstd}) ..."

    unmount_package_cache || true
    chroot_exit_teardown || true
    local arch="${TARGET_ARCH:-x86_64}"
    ensure_workspace_root
    host_priv rm -rf "$WORKSPACE_IMAGE"
    if [[ ! -d "$WORKSPACE_CHROOT/image" ]]; then
        >&2 echo "ERROR: Missing $WORKSPACE_CHROOT/image. Re-run build_image (or run_chroot) first."
        exit 1
    fi
    host_priv cp -a "$WORKSPACE_CHROOT/image" "$WORKSPACE_IMAGE"

    if [[ "${RUN_MKARCHISO:-0}" == "1" ]]; then
        local prof_dir="${TARGET_EXPORT_PROFILE:-$WORKSPACE_DIR/exported-profile}"
        export_archiso_profile "$prof_dir"
        if command -v mkarchiso >/dev/null 2>&1; then
            ensure_output_dir
            host_priv mkarchiso -v -w "$WORKSPACE_DIR/mkarchiso-work" -o "$OUTPUT_DIR" "$prof_dir"
            return 0
        fi
        ui_warn "mkarchiso not found; continuing with built-in xorriso ISO assembly."
    fi

    host_priv mkdir -p "$WORKSPACE_IMAGE/arch/${arch}"

    if [[ "${TARGET_ISO_COMP:-zstd}" == "erofs" ]]; then
        local erofs_out="$WORKSPACE_IMAGE/arch/${arch}/airootfs.erofs"
        host_priv rm -f "$erofs_out"
        echo "=====> Creating EROFS rootfs image ..."
        host_priv mkfs.erofs -zlz4hc,12 -E ztailpacking \
            --exclude-regex='^(image(/.*)?|boot/.+|tmp/.+|var/tmp/.+|var/cache/pacman/pkg/.+|var/lib/pacman/sync/.+)$' \
            "$erofs_out" "$WORKSPACE_CHROOT"
        ( cd "$WORKSPACE_IMAGE/arch/${arch}" && sha512sum airootfs.erofs | host_priv tee airootfs.sha512 >/dev/null )
    else
        local -a sfs_comp_opts=(-comp zstd -Xcompression-level 15 -b 1M)
        if [[ "${TARGET_ISO_COMP:-zstd}" == "xz" ]]; then
            sfs_comp_opts=(-comp xz -Xbcj x86 -b 1M -Xdict-size 1M)
        fi
        echo "=====> Creating SquashFS rootfs image (${TARGET_ISO_COMP:-zstd}) ..."
        host_priv mksquashfs "$WORKSPACE_CHROOT" "$WORKSPACE_IMAGE/arch/${arch}/airootfs.sfs" \
            -noappend -no-duplicates -no-recovery \
            -wildcards \
            "${sfs_comp_opts[@]}" \
            -e "var/cache/pacman/pkg/*" \
            -e "var/lib/pacman/sync/*" \
            -e "boot/*" \
            -e "root/.cache/*" \
            -e "tmp/*" \
            -e "tmp/.*" \
            -e "var/tmp/*" \
            -e "image"
        ( cd "$WORKSPACE_IMAGE/arch/${arch}" && sha512sum airootfs.sfs | host_priv tee airootfs.sha512 >/dev/null )
    fi

    if [[ ! -f "$WORKSPACE_IMAGE/boot/grub/efiboot.img" ]] || [[ ! -f "$WORKSPACE_IMAGE/boot/grub/bios.img" ]]; then
        >&2 echo "Missing GRUB efiboot.img or bios.img. Aborting."
        exit 1
    fi

    local boot_hybrid_img="$WORKSPACE_CHROOT/usr/lib/grub/i386-pc/boot_hybrid.img"
    if [[ ! -f "$boot_hybrid_img" ]]; then
        >&2 echo "Missing $boot_hybrid_img. Cannot build hybrid BIOS/UEFI ISO."
        exit 1
    fi

    local iso_volid
    iso_volid="$(printf '%s_%s' "$([[ "$AVB_DISTRO" == "cachyos" ]] && echo CACHYOS || echo ARCH)" "$ISO_LABEL_DATE")"

    ensure_output_dir
    pushd "$WORKSPACE_IMAGE" >/dev/null || exit 1

    local esp_type_guid="28732ac11ff8d211ba4b00a0c93ec93b"
    local iso_mbr_type_guid="a2a0d0ebe5b9334487c068b6b72699c7"

    host_priv xorriso \
        -no_rc \
        -as mkisofs \
        -r -V "$iso_volid" \
        -J -joliet-long \
        -l \
        -iso-level 3 \
        -full-iso9660-filenames \
        -o "$OUTPUT_DIR/$TARGET_NAME.iso" \
        --grub2-mbr "$boot_hybrid_img" \
        -partition_offset 16 \
        --mbr-force-bootable \
        -append_partition 2 "$esp_type_guid" boot/grub/efiboot.img \
        -appended_part_as_gpt \
        -iso_mbr_part_type "$iso_mbr_type_guid" \
        -c boot.catalog \
        -b boot/grub/bios.img \
            -no-emul-boot \
            -boot-load-size 4 \
            -boot-info-table \
            --grub2-boot-info \
        -eltorito-alt-boot \
        -e '--interval:appended_partition_2:all::' \
            -no-emul-boot \
        .

    popd >/dev/null || exit 1

    write_iso_hashes
    fix_iso_output_ownership
    if [[ "${ADVANCED_MODE:-0}" != "1" ]]; then clean_workspace; fi
}

function iso_print_build_result() {
    local iso_path="${OUTPUT_DIR:-?}/${TARGET_NAME:-image}.iso"
    if [[ ! -f "$iso_path" ]]; then
        ui_heading "Build finished"
        ui_info "No ISO produced at $iso_path (this is expected for partial runs)."
        return 0
    fi
    local size=""
    size="$(du -h --apparent-size "$iso_path" 2>/dev/null | awk '{print $1}')"

    ui_heading "Build complete"
    ui_kv "ISO"    "$iso_path"
    ui_kv "Size"   "${size:-unknown}"
    [[ -f "$iso_path.sha1" ]]   && ui_kv "SHA1"   "$(awk '{print $1}' "$iso_path.sha1")"
    [[ -f "$iso_path.sha256" ]] && ui_kv "SHA256" "$(awk '{print $1}' "$iso_path.sha256")"
    echo
    echo "  Next steps:"
    echo "    Write the ISO to a USB stick (dd / Ventoy / Rufus / balenaEtcher) or test in QEMU:"
    echo "      qemu-system-x86_64 -cdrom ${iso_path} -m 4096 -enable-kvm"
    if is_tiny_profile; then
        echo "    Tiny CLI ISO: choose Standard Live or Tiny Core RAM Mode (copytoram) in GRUB;"
        echo "    use 'tce-load -wi <pkg>', 'tce-ab', 'filetool -b', 'sudo install-system', or 'archinstall'."
    elif [[ "${TARGET_IMAGE_PROFILE:-desktop}" == "cli" ]]; then
        echo "    CLI/TTY-only ISO: boots to root TTY1; run 'sudo install-system' or 'archinstall'."
    elif is_gaming_profile; then
        echo "    Gaming/Deck Mode ISO: boots into Gamescope Steam Deck UI; switch to Desktop anytime."
    else
        echo "    Desktop ISO: launch Calamares, 'sudo install-system', or 'archinstall'."
    fi
    echo
}
