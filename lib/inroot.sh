# Programs of an installed system run inside its root directory, as
# arch-chroot runs them: a snapshot's own mkinitcpio for booting it. For a
# rollback also its kernels' boot files and its sbctl with its keys.
# shellcheck shell=bash

# Mount the API file systems below the system root $1 as arch-chroot does:
# /proc, /sys (read-only) with the firmware's EFI variables, /dev and an
# empty /run and /tmp. sbctl reads Secure Boot's state from the EFI
# variables. As in arch-chroot they may be missing. On failure the ones
# already mounted are unmounted again.
root_mount_api() {
    local root=$1 efivars=$1/sys/firmware/efi/efivars
    if mount -t proc -o nosuid,noexec,nodev proc "$root/proc" &&
        mount -t sysfs -o nosuid,noexec,nodev,ro sys "$root/sys" &&
        mount -t devtmpfs -o mode=0755,nosuid udev "$root/dev" &&
        mount -t tmpfs -o mode=0755,nosuid,nodev run "$root/run" &&
        mount -t tmpfs -o mode=1777,strictatime,nodev,nosuid tmp "$root/tmp"; then
        if [[ -d $efivars ]]; then
            mount -t efivarfs -o nosuid,noexec,nodev efivarfs "$efivars" 2>/dev/null
        fi
        return 0
    fi
    root_unmount_api "$root"
    return 1
}

# Unmount what root_mount_api mounted below $1. Prints the errors.
root_unmount_api() {
    local dir rc=0
    for dir in sys/firmware/efi/efivars tmp run dev sys proc; do
        if mountpoint -q "$1/$dir"; then
            umount "$1/$dir" 2>&1 || rc=1
        fi
    done
    return "$rc"
}

# Run the command $2... of the system root $1 inside it, with a clean
# environment: links resolve inside the root, relative paths start at its /
root_run() {
    local root=$1
    shift
    env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/bin LANG=C.UTF-8 chroot "$root" "$@"
}
