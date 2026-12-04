#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    ROOT=$FAKE/root
    mkdir -p "$ROOT"
    : > "$FAKE/mounts"
}

# mount, umount and mountpoint on the mount table in $FAKE/mounts. A mount
# of the type in $FAKE/mount-fails fails, as does an unmount of the path in
# $FAKE/busy.
mount() {
    printf 'mount %s\n' "$*" >> "$CALLS"
    if [[ $2 == "$(cat "$FAKE/mount-fails" 2>/dev/null)" ]]; then
        echo "mount: ${!#}: permission denied." >&2
        return 32
    fi
    printf '%s\n' "${!#}" >> "$FAKE/mounts"
}

umount() {
    printf 'umount %s\n' "$*" >> "$CALLS"
    if [[ $1 == "$(cat "$FAKE/busy" 2>/dev/null)" ]]; then
        echo "umount: $1: target is busy." >&2
        return 32
    fi
    grep -vxF -- "$1" "$FAKE/mounts" > "$FAKE/mounts.new" || :
    mv "$FAKE/mounts.new" "$FAKE/mounts"
}

mountpoint() {
    grep -qxF -- "${!#}" "$FAKE/mounts"
}

@test "root_mount_api: /proc, /sys read-only, /dev, an empty /run and /tmp below the root" {
    run root_mount_api "$ROOT"
    [ "$status" -eq 0 ]
    [ "$(cat "$CALLS")" = "$(printf 'mount %s\n' \
        "-t proc -o nosuid,noexec,nodev proc $ROOT/proc" \
        "-t sysfs -o nosuid,noexec,nodev,ro sys $ROOT/sys" \
        "-t devtmpfs -o mode=0755,nosuid udev $ROOT/dev" \
        "-t tmpfs -o mode=0755,nosuid,nodev run $ROOT/run" \
        "-t tmpfs -o mode=1777,strictatime,nodev,nosuid tmp $ROOT/tmp")" ]
}

@test "root_mount_api: the firmware's EFI variables for sbctl, unmounted before /sys" {
    local efivars=$ROOT/sys/firmware/efi/efivars
    # What the fresh /sys shows on a UEFI machine
    mkdir -p "$efivars"
    root_mount_api "$ROOT"
    [ "$(tail -n 1 "$CALLS")" = "mount -t efivarfs -o nosuid,noexec,nodev efivarfs $efivars" ]
    : > "$CALLS"
    root_unmount_api "$ROOT"
    [ "$(cat "$CALLS")" = "$(printf 'umount %s\n' "$efivars" "$ROOT/tmp" "$ROOT/run" "$ROOT/dev" \
        "$ROOT/sys" "$ROOT/proc")" ]
    [ ! -s "$FAKE/mounts" ]
}

@test "root_mount_api: without the EFI variables the rest is mounted, as arch-chroot does" {
    mkdir -p "$ROOT/sys/firmware/efi/efivars"
    echo efivarfs > "$FAKE/mount-fails"
    run root_mount_api "$ROOT"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(cat "$FAKE/mounts")" = "$(printf '%s\n' "$ROOT/proc" "$ROOT/sys" "$ROOT/dev" "$ROOT/run" \
        "$ROOT/tmp")" ]
}

@test "root_mount_api: a failed mount unmounts the ones before it" {
    echo devtmpfs > "$FAKE/mount-fails"
    run root_mount_api "$ROOT"
    [ "$status" -eq 1 ]
    [ "$(grep '^umount' "$CALLS")" = "$(printf 'umount %s\n' "$ROOT/sys" "$ROOT/proc")" ]
    [ ! -s "$FAKE/mounts" ]
}

@test "root_unmount_api: the last mount first, the errors printed" {
    root_mount_api "$ROOT"
    : > "$CALLS"
    echo "$ROOT/dev" > "$FAKE/busy"
    run root_unmount_api "$ROOT"
    [ "$status" -eq 1 ]
    [ "$output" = "umount: $ROOT/dev: target is busy." ]
    [ "$(grep '^umount' "$CALLS")" = "$(printf 'umount %s\n' "$ROOT/tmp" "$ROOT/run" "$ROOT/dev" \
        "$ROOT/sys" "$ROOT/proc")" ]
    [ "$(cat "$FAKE/mounts")" = "$ROOT/dev" ]
}

@test "root_run: chroot into the root with a clean environment" {
    env() {
        printf 'env %s\n' "$*" >> "$CALLS"
    }
    FOO=bar root_run "$ROOT" mkinitcpio -k 7.3.6-arch1-2
    [ "$(cat "$CALLS")" = "env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/bin LANG=C.UTF-8 chroot $ROOT mkinitcpio -k 7.3.6-arch1-2" ]
}
