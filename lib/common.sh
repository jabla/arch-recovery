# Settings and helpers shared by the host command and the recovery image.
# shellcheck shell=bash
# shellcheck disable=SC2034 # the settings are used by the other files

PKGNAME=arch-recovery
PKGLIB=/usr/lib/arch-recovery
STATE_DIR=/var/lib/arch-recovery
IMAGE_FILE=arch-recovery.efi
# The image on the ESP and the label of its firmware entry
ESP_IMAGE=EFI/Linux/$IMAGE_FILE
LABEL='Arch Linux Recovery'

# System paths, replaced by the tests
SYS_EFI=/sys/firmware/efi
# Where the ESP has to be mounted
ESP_MOUNT=/boot
MODULES_DIR=/usr/lib/modules
VCONSOLE_CONF=/etc/vconsole.conf
FSTAB=/etc/fstab
# systemd's table of console keymaps and their XKB layouts (localectl's)
KBD_MODEL_MAP=/usr/share/systemd/kbd-model-map
KMSG=/dev/kmsg
# The installed system's root in the recovery
SYSROOT=/sysroot
# Booting a snapshot: the running kernel's command line and where the
# recovery mounts the snapshot for its mkinitcpio
PROC_CMDLINE=/proc/cmdline
BOOT_DIR=/run/arch-recovery
# Where the snapshot's overlay holds the recovery's rollback, notifier and
# lib files: no package installs into /usr/local, so the arch-recovery
# package of the snapshot keeps its own files
OVERLAY_LIB=/usr/local/lib/arch-recovery
# Runtime files: the rollback's lock, log and working directory
RUN_DIR=/run

# Messages on stdout and stderr. They never fail: a terminal that is gone
# must not change what the caller does.
msg() {
    printf 'arch-recovery: %s\n' "$*" || :
}

err() {
    printf 'arch-recovery: %s\n' "$*" >&2 || :
}

# Value of $2 in the environment-style file $1 (vconsole.conf, os-release):
# the last assignment, without quotes. Fails when the file or key is missing.
env_value() {
    local file=$1 key=$2 line value found=
    [[ -r $file ]] || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line == "$key="* ]]; then
            value=${line#"$key="}
            found=1
        fi
    done < "$file"
    [[ -n $found ]] || return 1
    if [[ $value == \"*\" || $value == \'*\' ]]; then
        value=${value:1:-1}
    fi
    printf '%s\n' "$value"
}

# Read the KEY="value" pairs of a line of lsblk -P or findmnt -P output into
# the associative array named $2, with \xNN escapes decoded
read_pairs() {
    local -n pairs_=$2
    local rest=$1 key value re='^[[:space:]]*([A-Za-z0-9_]+)="([^"]*)"(.*)$'
    pairs_=()
    while [[ $rest =~ $re ]]; do
        key=${BASH_REMATCH[1]}
        printf -v value '%b' "${BASH_REMATCH[2]}"
        rest=${BASH_REMATCH[3]}
        pairs_["$key"]=$value
    done
}

is_uefi() {
    [[ -d $SYS_EFI ]]
}

# A container lacks the devices, udev data and EFI variables of the booted
# system (systemd-nspawn of the recovery's chroot, docker, podman). pacstrap
# and arch-chroot add only a PID namespace (container-other) and keep them.
in_container() {
    local virt
    virt=$(systemd-detect-virt --container 2>/dev/null) || return 1
    [[ $virt != container-other ]]
}

# A booted snapshot runs on an overlay root but shares the ESP and the
# firmware entries with the installed system
booted_snapshot() {
    [[ $(findmnt -no FSTYPE / 2>/dev/null) == overlay ]] && ! in_container
}

# True when $1 is the root directory of a Btrfs subvolume
is_subvolume() {
    [[ $(stat -c %i -- "$1" 2>/dev/null) == 256 &&
        $(stat -f -c %T -- "$1" 2>/dev/null) == btrfs ]]
}
