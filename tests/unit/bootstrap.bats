#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    SYSROOT=$FAKE/sysroot
    KMSG=$FAKE/kmsg
    mkdir -p "$SYSROOT/etc"
    LUKS_CMDLINE=$(cat "$FIXTURES/ai45-luks/recovery-cmdline.txt")
    ROOT_DEV=/dev/disk/by-uuid/d77043ba-65d8-4704-b66b-98dbf8731e00
    touch "$FAKE/root-ready"
}

# systemd's failed units from $FAKE/failed-units. udevadm, mount and kmscon
# logged. udev has the root ready at once with $FAKE/root-ready, else after
# a wait unless $FAKE/root-missing exists or Ctrl+C ends the wait with
# $FAKE/ctrl-c. mount and kmscon fail when $FAKE/<command>-fails exists.
systemctl() {
    printf 'systemctl %s\n' "$*" >> "$CALLS"
    [[ $* == "list-units --state=failed --plain --no-legend --no-pager systemd-cryptsetup@*.service" ]] ||
        return 1
    cat "$FAKE/failed-units" 2>/dev/null || :
}

udevadm() {
    printf 'udevadm %s\n' "$*" >> "$CALLS"
    [[ ! -f $FAKE/root-ready ]] || return 0
    if [[ $2 != --timeout=0 && -f $FAKE/ctrl-c ]]; then
        # The terminal sends SIGINT to its whole foreground process group
        trap -p INT QUIT TSTP > "$FAKE/traps"
        kill -INT "$BASHPID"
        return 130
    fi
    if [[ $2 != --timeout=0 && ! -f $FAKE/root-missing ]]; then
        return 0
    fi
    echo "Timed out for waiting devices being initialized." >&2
    return 1
}

mount() {
    printf 'mount %s\n' "$*" >> "$CALLS"
    if [[ -f $FAKE/mount-fails ]]; then
        echo "mount: $SYSROOT: wrong fs type, bad option, bad superblock on $ROOT_DEV." >&2
        return 32
    fi
}

findmnt() {
    printf 'findmnt %s\n' "$*" >> "$CALLS"
    [[ $* == "-no SOURCE,OPTIONS --mountpoint $SYSROOT" ]] || return 1
    # As the bootstrap logged it on ai45-luks
    echo '/dev/mapper/root[/@] ro,relatime,space_cache=v2,subvolid=256,subvol=/@'
}

kmscon() {
    printf 'kmscon %s\n' "$*" >> "$CALLS"
    [[ ! -f $FAKE/kmscon-fails ]]
}

@test "failed_unlocks: systemd's failed cryptsetup units by name, escapes decoded" {
    cp "$FIXTURES/ai45-luks/recovery-failed-cryptsetup.txt" "$FAKE/failed-units"
    [ "$(failed_unlocks)" = root ]
    # A mapping name with a dash, as rd.luks.uuid= names them (luks-<uuid>)
    sed 's/@root\./@luks\\x2dea795cbd./; s/for root$/for luks-ea795cbd/' \
        "$FIXTURES/ai45-luks/recovery-failed-cryptsetup.txt" >> "$FAKE/failed-units"
    [ "$(failed_unlocks)" = "$(printf '%s\n' root luks-ea795cbd)" ]
}

@test "failed_unlocks: nothing when every unlock worked" {
    [ -z "$(failed_unlocks)" ]
}

@test "mount_sysroot: the image's root read-only at /sysroot with its subvolume" {
    local base uuid
    for base in ai45-luks ai45-snapper; do
        : > "$CALLS"
        : > "$KMSG"
        uuid=$(cmdline_value "$(cat "$FIXTURES/$base/recovery-cmdline.txt")" root)
        run mount_sysroot "$(cat "$FIXTURES/$base/recovery-cmdline.txt")"
        [ "$status" -eq 0 ]
        [ -z "$output" ]
        called "^udevadm wait --timeout=0 /dev/disk/by-uuid/${uuid#UUID=}\$"
        called "^mount -o subvol=/@,ro /dev/disk/by-uuid/${uuid#UUID=} $SYSROOT\$"
        [ "$(cat "$KMSG")" = \
            'arch-recovery: root mounted: /dev/mapper/root[/@] ro,relatime,space_cache=v2,subvolid=256,subvol=/@' ]
    done
}

@test "mount_sysroot: rootfstype= taken, ro after the rootflags= wins over rw" {
    run mount_sysroot "root=/dev/vda2 rootflags=rw,subvol=/@ rootfstype=btrfs"
    [ "$status" -eq 0 ]
    called "^udevadm wait --timeout=0 /dev/vda2\$"
    called "^mount -o rw,subvol=/@,ro -t btrfs /dev/vda2 $SYSROOT\$"
}

@test "mount_sysroot: without rootflags= only ro" {
    run mount_sysroot "root=/dev/vda2"
    [ "$status" -eq 0 ]
    called "^mount -o ro /dev/vda2 $SYSROOT\$"
}

@test "mount_sysroot: without root= it says so and mounts nothing" {
    run mount_sysroot "quiet rootflags=subvol=/@"
    [ "$status" -eq 1 ]
    [ "$output" = 'arch-recovery: the kernel command line names no root file system (root=)' ]
    run ! called '^(udevadm|mount) '
    grep -q 'names no root file system' "$KMSG"
}

@test "mount_sysroot: a root= form other than the image's is named" {
    run mount_sysroot "root=LABEL=arch"
    [ "$status" -eq 1 ]
    [ "$output" = 'arch-recovery: unknown root device root=LABEL=arch' ]
    run ! called '^mount '
}

@test "mount_sysroot: LUKS not unlocked, said at once without waiting for the root" {
    rm "$FAKE/root-ready"
    cp "$FIXTURES/ai45-luks/recovery-failed-cryptsetup.txt" "$FAKE/failed-units"
    run mount_sysroot "$LUKS_CMDLINE"
    [ "$status" -eq 1 ]
    [ "$output" = 'arch-recovery: could not unlock the encrypted disk root' ]
    [ "$(cat "$KMSG")" = 'arch-recovery: could not unlock the encrypted disk root' ]
    run ! called '^(udevadm wait --timeout=30|mount) '
}

@test "wait_root: a root that is there needs no LUKS check, a failed unlock of another disk is no matter" {
    echo 'systemd-cryptsetup@data.service loaded failed failed Cryptography Setup for data' \
        > "$FAKE/failed-units"
    run wait_root "$ROOT_DEV"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run ! called '^(systemctl|udevadm wait --timeout=30) '
}

@test "wait_root: a root that comes late: a line that it waits, then udev's wait" {
    rm "$FAKE/root-ready"
    run wait_root "$ROOT_DEV"
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: waiting for the root device $ROOT_DEV" ]
    [ "$(grep '^udevadm' "$CALLS")" = "$(printf 'udevadm wait --timeout=%s %s\n' 0 "$ROOT_DEV" 30 "$ROOT_DEV")" ]
}

@test "mount_sysroot: a root that never appears is named after udev's wait" {
    rm "$FAKE/root-ready"
    touch "$FAKE/root-missing"
    run mount_sysroot "$LUKS_CMDLINE"
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf '%s\n' "arch-recovery: waiting for the root device $ROOT_DEV" \
        'Timed out for waiting devices being initialized.' \
        "arch-recovery: the root device $ROOT_DEV did not appear")" ]
    run ! called '^mount '
}

@test "mount_sysroot: a failed mount shows mount's error and names the device" {
    touch "$FAKE/mount-fails"
    run mount_sysroot "$LUKS_CMDLINE"
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "mount: $SYSROOT: wrong fs type, bad option, bad superblock on $ROOT_DEV." ]
    [ "${lines[1]}" = "arch-recovery: could not mount $ROOT_DEV at $SYSROOT" ]
    [ "$(cat "$KMSG")" = "arch-recovery: could not mount $ROOT_DEV at $SYSROOT" ]
}

@test "bootstrap: the menu in kmscon on tty1 with the system's keyboard layout, after the root" {
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf-de.txt" "$SYSROOT/etc/vconsole.conf"
    run bootstrap "$LUKS_CMDLINE"
    # kmscon leaves Shift+Up/Down and Shift+PgUp/PgDn to the menu's panes.
    # The menu gets kmscon's layouts.
    called "^kmscon --no-libseat --no-hwaccel --no-reset-env --vt=1 --font-engine=pango --font-size=20 \
--xkb-layout=de,us --xkb-options=grp:alt_shift_toggle --xkb-variant=nodeadkeys --grab-scroll-up= \
--grab-scroll-down= --grab-page-up= --grab-page-down= --term=xterm-256color --login --oneshot -- \
$PKGLIB/menu de,us\$"
    [ "$(grep -oE '^(mount|kmscon) ' "$CALLS")" = "$(printf '%s\n' 'mount ' 'kmscon ')" ]
}

@test "bootstrap: when the menu ends it says how to reboot" {
    run bootstrap "$LUKS_CMDLINE"
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf '%s\n' 'arch-recovery: the recovery menu ended' \
        'arch-recovery: press Ctrl+Alt+Del to reboot')" ]
}

@test "bootstrap: on a failure no menu, how to reboot and no emergency shell" {
    touch "$FAKE/mount-fails"
    run bootstrap "$LUKS_CMDLINE"
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = 'arch-recovery: press Ctrl+Alt+Del to reboot' ]
    [[ ${output,,} != *emergency* && ${output,,} != *shell* ]]
    run ! called '^kmscon '
}

@test "bootstrap: Ctrl+C while it waits for the root ends the wait, then how to reboot" {
    rm "$FAKE/root-ready"
    touch "$FAKE/ctrl-c"
    run bootstrap "$LUKS_CMDLINE"
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = 'arch-recovery: press Ctrl+Alt+Del to reboot' ]
    grep -q "trap -- ':' SIGQUIT" "$FAKE/traps"
    grep -q "trap -- '' SIGTSTP" "$FAKE/traps"
    run ! called '^kmscon '
}

@test "arch-recovery.service: no udev settle, the bootstrap waits for its root" {
    run grep -E '^[^#]*udev-settle' "$REPO/image/usr/lib/systemd/system/arch-recovery.service"
    [ "$status" -eq 1 ]
}

@test "arch-recovery.service: no emergency target on failure, the image's root is locked" {
    run grep -E '^[^#]*(OnFailure|emergency)' "$REPO/image/usr/lib/systemd/system/arch-recovery.service"
    [ "$status" -eq 1 ]
}

@test "arch-recovery.service: a reboot waits for a running rollback, which ignores SIGTERM" {
    grep -qx 'TimeoutStopSec=infinity' "$REPO/image/usr/lib/systemd/system/arch-recovery.service"
}

