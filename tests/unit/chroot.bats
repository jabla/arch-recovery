#!/usr/bin/env bats

load helpers
load sysroot

setup() {
    setup_lib
    fake_sysroot
    printf '%s\n' "$SYSROOT" > "$FAKE/mounts"
    RUN_DIR=$BATS_TEST_TMPDIR/run
    mkdir -p "$RUN_DIR"
}

# mount, umount, findmnt and systemd-nspawn on the mount table in
# $FAKE/mounts (one mount point per line, in the order of mounting)
mount() {
    local target rc=0
    printf 'mount %s\n' "$*" >> "$CALLS"
    case "$*" in
        "-o remount,rw $SYSROOT")
            if [[ -f $FAKE/rw-fails ]]; then
                echo "mount: $SYSROOT: cannot remount read-write." >&2
                return 32
            fi
            ;;
        "-o remount,ro $SYSROOT")
            if [[ -f $FAKE/ro-fails ]]; then
                echo "mount: $SYSROOT: mount point is busy." >&2
                return 32
            fi
            ;;
        "--all --fstab $SYSROOT/etc/fstab --target-prefix $SYSROOT")
            # As mount -a: every entry but swap and the mounted root, an
            # entry fails without its mount point
            while read -r target; do
                if [[ -d $SYSROOT$target ]]; then
                    printf '%s\n' "$SYSROOT$target" >> "$FAKE/mounts"
                else
                    echo "mount: $SYSROOT$target: mount point does not exist." >&2
                    rc=64
                fi
            done < <(awk '$1 !~ /^#/ && NF >= 3 && $2 != "/" && $3 != "swap" { print $2 }' \
                "$SYSROOT/etc/fstab")
            return "$rc"
            ;;
        *) return 1 ;;
    esac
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

findmnt() {
    local target
    printf 'findmnt %s\n' "$*" >> "$CALLS"
    [[ $* == "-nP -o TARGET -R --mountpoint $SYSROOT" ]] || return 1
    while IFS= read -r target; do
        printf 'TARGET="%s"\n' "$target"
    done < "$FAKE/mounts"
}

# nspawn ends as after Ctrl+] three times, else with the status in
# $FAKE/nspawn-status and the messages in $FAKE/nspawn-stderr
systemd-nspawn() {
    printf 'systemd-nspawn %s\n' "$*" >> "$CALLS"
    cp "$FAKE/mounts" "$FAKE/mounts-in-container"
    echo 'container console' # stdout: the container's console
    if [[ -f $FAKE/nspawn-status ]]; then
        cat "$FAKE/nspawn-stderr" >&2
        return "$(cat "$FAKE/nspawn-status")"
    fi
    echo 'Container sysroot terminated by signal KILL.' >&2
    return 1
}

# Line number of the first call that matches the ERE $1
call_line() {
    grep -nE -- "$1" "$CALLS" | head -n 1 | cut -d: -f1
}

@test "chroot_system: the fstab mounted in the container and unmounted after it" {
    run chroot_system
    [ "$status" -eq 0 ]
    [ "$(cat "$FAKE/mounts-in-container")" = "$(printf '%s\n' "$SYSROOT" "$SYSROOT/home" \
        "$SYSROOT/var/cache/pacman/pkg" "$SYSROOT/var/log" "$SYSROOT/boot")" ]
    [ "$(cat "$FAKE/mounts")" = "$SYSROOT" ]
    run ! called '^fzf'
}

@test "chroot_system: a container that fails keeps its messages on the screen until Enter" {
    printf '%s\n' "Directory $SYSROOT doesn't look like an OS root directory (os-release file is missing). Refusing." \
        > "$FAKE/nspawn-stderr"
    echo 1 > "$FAKE/nspawn-status"
    run chroot_system <<< ''
    [ "$status" -eq 0 ]
    [[ $output == *"doesn't look like an OS root directory"* ]]
    [[ $output == *'arch-recovery: the container ended with exit status 1.'*'Press Enter to return to the menu.'* ]]
    run ! called '^fzf'
    # Then unmounted and read-only again, as after any chroot
    [ "$(cat "$FAKE/mounts")" = "$SYSROOT" ]
    [ "$(tail -n 1 "$CALLS")" = "mount -o remount,ro $SYSROOT" ]
    [ -z "$(ls -A "$RUN_DIR")" ]
}

@test "chroot_system: leaving with Ctrl+] three times or a poweroff in the container asks nothing" {
    run chroot_system < /dev/null
    [[ $output == *'Container sysroot terminated by signal KILL.'* ]]
    [[ $output != *'Press Enter'* ]]
    echo 'Container sysroot has been shut down.' > "$FAKE/nspawn-stderr"
    echo 0 > "$FAKE/nspawn-status"
    run chroot_system < /dev/null
    [[ $output != *'Press Enter'* ]]
}

@test "chroot_system: no change to the system's resolv.conf and localtime" {
    run chroot_system
    called "^systemd-nspawn --boot --timezone=off --resolv-conf=off -D $SYSROOT\$"
}

@test "chroot_system: the root is writable only meanwhile" {
    run chroot_system
    [ "$(call_line "^mount -o remount,rw $SYSROOT\$")" -eq 1 ]
    (( $(call_line '^mount --all') < $(call_line '^systemd-nspawn') ))
    (( $(call_line '^umount') > $(call_line '^systemd-nspawn') ))
    [ "$(tail -n 1 "$CALLS")" = "mount -o remount,ro $SYSROOT" ]
}

@test "chroot_system: the last mount is unmounted first" {
    mkdir "$SYSROOT/boot/efi"
    printf 'UUID=AAAA-BBBB /boot/efi vfat rw 0 2\n' >> "$SYSROOT/etc/fstab"
    run chroot_system
    [ "$(grep '^umount' "$CALLS")" = "$(printf 'umount %s\n' "$SYSROOT/boot/efi" "$SYSROOT/boot" \
        "$SYSROOT/var/log" "$SYSROOT/var/cache/pacman/pkg" "$SYSROOT/home")" ]
}

@test "chroot_system: no container when the root cannot be made writable" {
    touch "$FAKE/rw-fails"
    run chroot_system
    [ "$status" -eq 1 ]
    called '^fzf .*--header=The root could not be made writable'
    called "^fzf-text mount: $SYSROOT: cannot remount read-write.\$"
    run ! called '^(mount --all|systemd-nspawn)'
}

@test "chroot_system: an fstab entry that fails is shown, the chroot starts when chosen, all is unmounted" {
    printf 'UUID=AAAA-BBBB /data ext4 rw 0 2\n' >> "$SYSROOT/etc/fstab"
    answer_fzf '^Start the chroot$'
    run chroot_system
    [ "$status" -eq 0 ]
    called '^fzf .*--header=Some fstab entries were not mounted'
    called "^fzf-text mount: $SYSROOT/data: mount point does not exist.\$"
    called '^systemd-nspawn'
    [ "$(cat "$FAKE/mounts")" = "$SYSROOT" ]
    [ "$(tail -n 1 "$CALLS")" = "mount -o remount,ro $SYSROOT" ]
}

@test "chroot_system: Esc or Back on the failed fstab entries starts no container" {
    local answer
    printf 'UUID=AAAA-BBBB /data ext4 rw 0 2\n' >> "$SYSROOT/etc/fstab"
    for answer in ESC '^Back to the menu$'; do
        : > "$CALLS"
        answer_fzf "$answer"
        run chroot_system
        [ "$(head -n 1 "$FAKE/fzf-input")" = 'Back to the menu' ]
        run ! called '^systemd-nspawn'
        # What mount -a mounted is unmounted, the root read-only again
        [ "$(cat "$FAKE/mounts")" = "$SYSROOT" ]
        [ "$(tail -n 1 "$CALLS")" = "mount -o remount,ro $SYSROOT" ]
        : > "$FAKE/fzf-input"
    done
}

@test "chroot_system: a file system that stays mounted is shown, the rest is unmounted" {
    echo "$SYSROOT/var/log" > "$FAKE/busy"
    run chroot_system
    called '^fzf .*--header=Some file systems stay mounted'
    called "^fzf-text umount: $SYSROOT/var/log: target is busy.\$"
    [ "$(cat "$FAKE/mounts")" = "$(printf '%s\n' "$SYSROOT" "$SYSROOT/var/log")" ]
    [ "$(tail -n 1 "$CALLS")" = "mount -o remount,ro $SYSROOT" ]
}

@test "chroot_system: a root that stays writable is shown" {
    touch "$FAKE/ro-fails"
    run chroot_system
    [ "$status" -eq 1 ]
    called '^fzf .*--header=The root stays writable'
    called "^fzf-text mount: $SYSROOT: mount point is busy.\$"
}

@test "unmount_below: nothing below the root, nothing to unmount" {
    run unmount_below "$SYSROOT"
    [ "$status" -eq 0 ]
    run ! called '^umount'
}
