# The menu's chroot: the installed system in a container.
# shellcheck shell=bash

# Unmount what is mounted below $1, not $1 itself, the last mount first.
# Prints the errors.
unmount_below() {
    local line i rc=0
    local -a targets=()
    local -A mnt
    while IFS= read -r line; do
        read_pairs "$line" mnt
        targets+=("${mnt[TARGET]-}")
    done < <(findmnt -nP -o TARGET -R --mountpoint "$1")
    for (( i = ${#targets[@]} - 1; i > 0; i-- )); do
        umount "${targets[i]}" 2>&1 || rc=1
    done
    return "$rc"
}

# Boot the system at $SYSROOT in a container until it ends. When nspawn
# fails, its messages and the container's stay on the screen until Enter.
# The menu's screens would hide them. Leaving with Ctrl+] three times is no
# failure, though nspawn then exits with 1 and "Container <name> terminated
# by signal KILL."
run_container() {
    local log status
    if ! log=$(mktemp "$RUN_DIR/$PKGNAME-nspawn.XXXXXX" 2>&1); then
        show_message 'The chroot cannot start' "$log"
        return 1
    fi
    { systemd-nspawn --boot --timezone=off --resolv-conf=off -D "$SYSROOT" 2>&1 1>&3 3>&- |
        tee "$log" >&2; } 3>&1
    status=${PIPESTATUS[0]}
    if (( status != 0 )) && ! grep -qE '^Container .+ terminated by signal KILL\.$' "$log"; then
        printf '\n%s ' "arch-recovery: the container ended with exit status $status." \
            'Press Enter to return to the menu.'
        read -r _
    fi
    rm -f "$log"
}

# Start the installed system in a container to repair it by hand, with the
# file systems of its fstab mounted: the ESP for mkinitcpio, /home and the
# subvolumes for logs and the package cache, so that nothing lands in the
# root's own directories below them. When some do not mount, the
# container starts only when chosen so. The root is writable meanwhile and
# read-only again afterwards. nspawn leaves the system's resolv.conf and
# localtime alone.
chroot_system() {
    local out
    if ! out=$(mount -o remount,rw "$SYSROOT" 2>&1); then
        show_message 'The root could not be made writable' "$out"
        return 1
    fi
    if out=$(mount --all --fstab "$SYSROOT/etc/fstab" --target-prefix "$SYSROOT" 2>&1) ||
        [[ $(choose_message 'Some fstab entries were not mounted' "$out" 'Back to the menu' \
            'Start the chroot') == 'Start the chroot' ]]; then
        run_container
    fi
    if ! out=$(unmount_below "$SYSROOT"); then
        show_message 'Some file systems stay mounted' "$out"
    fi
    if ! out=$(mount -o remount,ro "$SYSROOT" 2>&1); then
        show_message 'The root stays writable' "$out"
        return 1
    fi
}
