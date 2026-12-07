#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
}

@test "env_value: the last assignment, without quotes" {
    printf '%s\n' 'KEYMAP=us' 'FONT=x' 'KEYMAP="de-latin1"' > "$FAKE/conf"
    run env_value "$FAKE/conf" KEYMAP
    [ "$status" -eq 0 ]
    [ "$output" = de-latin1 ]
    printf "KEYMAP='fr'\n" > "$FAKE/conf"
    [ "$(env_value "$FAKE/conf" KEYMAP)" = fr ]
}

@test "env_value: the last line needs no newline" {
    printf 'FONT=x\nKEYMAP=de' > "$FAKE/conf"
    [ "$(env_value "$FAKE/conf" KEYMAP)" = de ]
}

@test "env_value: fails without the key or the file" {
    cp "$FIXTURES/ai45-snapper/etc-vconsole.conf.txt" "$FAKE/conf"
    run env_value "$FAKE/conf" XKBVARIANT
    [ "$status" -eq 1 ]
    run env_value "$FAKE/missing" KEYMAP
    [ "$status" -eq 1 ]
    [ "$(env_value "$FAKE/conf" XKBLAYOUT)" = us ]
}

@test "read_pairs: lsblk -P fields, escapes decoded, empty values kept" {
    local -A p
    read_pairs 'NAME="vda" TYPE="disk" FSTYPE="" LABEL="a\x20b\x22c"' p
    [ "${p[NAME]}" = vda ]
    [ "${p[TYPE]}" = disk ]
    [ -z "${p[FSTYPE]}" ]
    [ "${p[LABEL]}" = 'a b"c' ]
}

@test "in_container: podman and systemd-nspawn are containers" {
    echo podman > "$FAKE/container"
    in_container
    echo systemd-nspawn > "$FAKE/container"
    in_container
}

@test "in_container: pacstrap and arch-chroot (container-other) are not" {
    echo container-other > "$FAKE/container"
    run ! in_container
    rm "$FAKE/container"
    run ! in_container
}

@test "booted_snapshot: overlay root on a booted system" {
    echo overlay > "$FAKE/root-fstype"
    booted_snapshot
    echo btrfs > "$FAKE/root-fstype"
    run ! booted_snapshot
}

@test "booted_snapshot: not in a container with an overlay root" {
    echo overlay > "$FAKE/root-fstype"
    echo podman > "$FAKE/container"
    run ! booted_snapshot
}

@test "msg and err succeed when their output cannot be written" {
    msg text > /dev/full
    err text 2> /dev/full
}

@test "is_uefi: by /sys/firmware/efi" {
    run ! is_uefi
    mkdir -p "$SYS_EFI"
    is_uefi
}

@test "is_subvolume: a plain directory is none" {
    mkdir "$FAKE/dir"
    run ! is_subvolume "$FAKE/dir"
}
