#!/bin/bash
# build-vm.sh -- build a compressed Vanilla Arch Linux VM disk image (.img.xz + .qcow2.xz/.vdi.xz/.vmdk.xz/.vhdx.xz).
set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
SCRIPT_NAME="$(basename "$(readlink -f "$0")")"

AVB_DISTRO="arch"
AVB_OUTPUT_KIND="vm"
AVB_IMAGE_KIND="${AVB_IMAGE_KIND:-vm}"

# shellcheck source=lib/ui.sh
source "$SCRIPT_DIR/lib/ui.sh"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/disk-image.sh
source "$SCRIPT_DIR/lib/disk-image.sh"

if [[ "${1:-}" == "--chroot-internal" ]]; then
    chroot_main "$@"
else
    host_main "$@"
fi
