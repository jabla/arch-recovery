# Start-up of the recovery: the installed root read-only at $SYSROOT,
# then the menu in kmscon. The LUKS passphrase is asked before: systemd's
# cryptsetup generator unlocks the rd.luks.name= device of the image's
# command line.
# arch-recovery.service starts after it.
# shellcheck shell=bash

# The names of the LUKS devices systemd could not unlock (its cryptsetup
# units that failed, as after three wrong passphrases)
failed_unlocks() {
    local unit rest
    systemctl list-units --state=failed --plain --no-legend --no-pager \
        'systemd-cryptsetup@*.service' 2>/dev/null |
        while read -r unit rest; do
            unit=${unit#systemd-cryptsetup@}
            printf '%b\n' "${unit%.service}"
        done
}

# A line in the kernel log, which a serial console shows too
kmsg_line() {
    printf 'arch-recovery: %s\n' "$*" >> "$KMSG"
}

# Why the start-up failed: on the screen and in the kernel log
bootstrap_error() {
    err "$*"
    kmsg_line "$*"
}

# Wait until udev has set up the root device $1. When it is missing and
# systemd could not unlock a LUKS device, its prompt is over: no wait.
wait_root() {
    local failed
    udevadm wait --timeout=0 "$1" 2>/dev/null && return 0
    failed=$(failed_unlocks)
    if [[ -n $failed ]]; then
        bootstrap_error "could not unlock the encrypted disk ${failed//$'\n'/, }"
        return 1
    fi
    msg "waiting for the root device $1"
    if ! udevadm wait --timeout=30 "$1"; then
        bootstrap_error "the root device $1 did not appear"
        return 1
    fi
}

# Mount the root file system of the kernel command line $1 read-only at
# $SYSROOT, with its rootflags= and rootfstype=
mount_sysroot() {
    local root dev flags fstype
    local -a opts
    if ! root=$(cmdline_value "$1" root); then
        bootstrap_error "the kernel command line names no root file system (root=)"
        return 1
    fi
    if ! dev=$(root_device "$root"); then
        bootstrap_error "unknown root device root=$root"
        return 1
    fi
    wait_root "$dev" || return 1
    flags=$(cmdline_value "$1" rootflags) || flags=
    opts=(-o "${flags:+$flags,}ro")
    if fstype=$(cmdline_value "$1" rootfstype); then
        opts+=(-t "$fstype")
    fi
    if ! mount "${opts[@]}" "$dev" "$SYSROOT"; then
        bootstrap_error "could not mount $dev at $SYSROOT"
        return 1
    fi
    kmsg_line "root mounted: $(findmnt -no SOURCE,OPTIONS --mountpoint "$SYSROOT")"
}

# The menu in kmscon on tty1, with the installed system's keyboard layout.
# The menu gets kmscon's layouts, which a rollback does not change. kmscon
# leaves Shift+Up/Down and Shift+PgUp/PgDn to the menu, which scrolls its
# text panes with them (kmscon would scroll its own history).
start_menu() {
    local conf=$SYSROOT/etc/vconsole.conf
    local -a xkb
    mapfile -t xkb < <(kmscon_xkb_args "$conf")
    kmscon --no-libseat --no-hwaccel --no-reset-env --vt=1 --font-engine=pango --font-size=20 \
        "${xkb[@]}" --grab-scroll-up= --grab-scroll-down= --grab-page-up= --grab-page-down= \
        --term=xterm-256color --login --oneshot -- "$PKGLIB/menu" "$(xkb_layouts "$conf")"
}

# The root, then the menu until the reboot, for the kernel command line $1.
# Returns only when that fails, after saying how to reboot: the image has no
# shell to offer, its root account is locked. Until kmscon has the
# keyboard, Ctrl+C and Ctrl+\ on tty1 stop only the running command (the wait
# for the root), Ctrl+Z nothing.
bootstrap() {
    trap : INT QUIT
    trap '' TSTP
    if mount_sysroot "$1"; then
        start_menu
        bootstrap_error "the recovery menu ended"
    fi
    err "press Ctrl+Alt+Del to reboot"
    return 1
}
