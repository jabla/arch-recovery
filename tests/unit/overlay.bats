#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    # shellcheck source=initcpio/hooks/arch-recovery-overlay
    . "$REPO/initcpio/hooks/arch-recovery-overlay"
    fake_commands
}

# The commands of the runtime hook, logged, defined after the setup that
# needs the real ones. The one whose arguments contain the text in
# $FAKE/fails fails.
# shellcheck disable=SC2329 # called by the hook
fake_commands() {
    fake() {
        printf '%s\n' "$*" >> "$CALLS"
        [[ ! -s $FAKE/fails || $* != *"$(< "$FAKE/fails")"* ]]
    }
    mkdir() { fake mkdir "$@"; }
    mount() { fake mount "$@"; }
    umount() { fake umount "$@"; }
    cp() { fake cp "$@"; }
    rm() { fake rm "$@"; }
}

@test "overlay_root: a tmpfs with the overlay's files over the snapshot, without pacman's lock" {
    run overlay_root /sysroot
    [ "$status" -eq 0 ]
    [ "$(cat "$CALLS")" = "$(printf '%s\n' \
        'mkdir -p /arch-recovery/rw' \
        'mount -t tmpfs -o mode=0755 tmpfs /arch-recovery/rw' \
        'mkdir -m 0755 /arch-recovery/rw/upper /arch-recovery/rw/work' \
        'cp -a /arch-recovery/overlay/. /arch-recovery/rw/upper/' \
        'mount -t overlay -o lowerdir=/sysroot,upperdir=/arch-recovery/rw/upper,workdir=/arch-recovery/rw/work overlay /sysroot' \
        'rm -f /sysroot/var/lib/pacman/db.lck')" ]
}

@test "overlay_root: a failed overlay leaves the snapshot read-only, the tmpfs goes" {
    echo 'overlay /sysroot' > "$FAKE/fails"
    run overlay_root /sysroot
    [ "$status" -eq 1 ]
    [ "$output" = 'arch-recovery: the overlay failed, the snapshot stays read-only' ]
    [ "$(tail -n 1 "$CALLS")" = 'umount /arch-recovery/rw' ]
    run ! called '^rm'
}

@test "overlay_root: without a tmpfs nothing is mounted" {
    echo 'tmpfs' > "$FAKE/fails"
    run overlay_root /sysroot
    [ "$status" -eq 1 ]
    [ "$output" = 'arch-recovery: no tmpfs for the overlay, the snapshot stays read-only' ]
    run ! called '^(mount -t overlay|cp|rm)'
}

@test "run_latehook: the root of mkinitcpio's busybox init, /sysroot from version 42, else /new_root" {
    local dir=$BATS_TEST_TMPDIR
    overlay_root() { echo "overlay_root $*" >> "$CALLS"; }
    overlay_busybox_root "$dir/sysroot" "$dir/new_root"
    command mkdir "$dir/sysroot"
    overlay_busybox_root "$dir/sysroot" "$dir/new_root"
    [ "$(cat "$CALLS")" = "$(printf 'overlay_root %s\n' "$dir/new_root" "$dir/sysroot")" ]
    overlay_busybox_root() { echo "overlay_busybox_root $*" > "$CALLS"; }
    run_latehook
    [ "$(cat "$CALLS")" = 'overlay_busybox_root /sysroot /new_root' ]
}
