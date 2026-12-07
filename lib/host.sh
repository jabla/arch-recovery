# The host command: build the recovery, install it on the ESP, remove it.
# shellcheck shell=bash

usage() {
    cat <<EOF
Usage: arch-recovery <command>

Commands:
  setup     check this system, then build the recovery and install it
  check     check this system and show the state of the recovery
  rebuild   build the recovery image and install it on the ESP
  remove    remove the recovery from the ESP and the firmware boot menu
  help      show this text

The pacman hooks run "arch-recovery hook-update" after package installs and
updates. "arch-recovery hook-remove" runs before the package is removed.
EOF
}

require_root() {
    (( EUID == 0 )) && return 0
    err "this command needs root"
    return 1
}

# The record of setup: from then on pacman keeps the recovery up to date. In
# the state directory, so it stays with the recovery on the ESP when a
# rollback replaces the root.
is_set_up() {
    [[ -f $STATE_DIR/set-up ]]
}

NOT_SET_UP='installed but not set up: run sudo arch-recovery setup'

# The hint for a system that is not set up when the packages $@ of the
# transaction include arch-recovery: at its install and every upgrade
hint_setup() {
    [[ " $* " != *" $PKGNAME "* ]] || msg "$NOT_SET_UP"
}

# Remove the recovery from the ESP and its firmware entry. Says what is left
# and fails then.
remove_recovery() {
    local esp rc=0
    # After a build that runs. Without the state directory none runs.
    if [[ -d $STATE_DIR ]]; then
        lock_state_dir || return 1
    fi
    if esp=$(find_esp); then
        if ! esp_remove "$esp"; then
            err "removing $esp/$ESP_IMAGE failed: remove it by hand"
            rc=1
        fi
    else
        err "no ESP is mounted: remove $ESP_IMAGE from it by hand"
        rc=1
    fi
    # The entries are found by the mounted ESP's partition
    if is_uefi && ! { [[ -n $esp ]] && remove_firmware_entries "$esp"; }; then
        err "the firmware boot entry \"$LABEL\" was not removed: delete it with" \
            "efibootmgr -b <number> -B, efibootmgr lists its number"
        rc=1
    fi
    return "$rc"
}

# Empty the state directory: the record, the image's inputs and the marks.
# The directory stays for the next setup.
clear_state() {
    [[ -d $STATE_DIR ]] || return 0
    lock_state_dir && find "$STATE_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
}

# Build the image and install it with its firmware entry.
# Returns 0 when done, 1 when it failed, 2 when the build has to wait for
# another package install or update ("pending").
rebuild() {
    local esp kver cmdline image
    prepare_state_dir && lock_state_dir && esp=$(find_esp) || return 1
    touch "$STATE_DIR/pending"
    if ! kver=$(pick_kernel); then
        msg "the running kernel $(uname -r) is no longer installed: the next package" \
            "install or update after a reboot builds the recovery"
        return 2
    fi
    if ! cmdline=$(recovery_cmdline); then
        err "the root file system of this system was not found"
        return 1
    fi
    new_workdir || return 1
    image=$WORK/$IMAGE_FILE
    printf '%s\n' "$cmdline" > "$WORK/cmdline" || return 1
    msg "building the recovery with kernel $kver"
    if ! build_image "$kver" "$image" "$WORK/cmdline" || ! image_inputs "$image" > "$WORK/inputs"; then
        err "the build failed, the recovery keeps its current image"
        return 1
    fi
    if ! sign_if_wanted "$image" || ! esp_copy "$image" "$esp/$ESP_IMAGE"; then
        err "installing the recovery on the ESP at $esp failed"
        return 1
    fi
    # The copy of the image that older versions kept goes
    rm -f -- "$STATE_DIR/$IMAGE_FILE" && mv -f "$WORK/inputs" "$STATE_DIR/inputs" || return 1
    # The mark of the firmware entry replaces the mark of the build: should
    # this run stop before the entry is in place, the next package install or
    # update adds it
    touch "$STATE_DIR/firmware-pending" || return 1
    rm -f "$STATE_DIR/pending"
    # An addon of an older version adds its own command line
    esp_remove_addon "$esp"
    # The command line of the image on the ESP, for build_reason
    mv -f "$WORK/cmdline" "$STATE_DIR/cmdline"
    msg "installed $esp/$ESP_IMAGE ($(du -h --apparent-size "$esp/$ESP_IMAGE" | cut -f1))"
    if ! add_firmware_entry "$esp"; then
        err "adding the firmware boot entry \"$LABEL\" failed: the next package install or" \
            "update tries again"
        return 1
    fi
}

# Add the firmware entry of the image on the ESP at $1. When that fails, the
# mark firmware-pending has the next package install or update try again.
add_firmware_entry() {
    if ensure_firmware_entry "$1"; then
        rm -f "$STATE_DIR/firmware-pending"
        return 0
    fi
    touch "$STATE_DIR/firmware-pending"
    return 1
}

# Try the firmware entry again when adding it failed before, also when the
# image is up to date. A failure only warns: it may last, as with a full
# NVRAM.
retry_firmware_entry() {
    local esp
    [[ -f $STATE_DIR/firmware-pending ]] || return 0
    if ! is_uefi || ! esp=$(find_esp); then
        return 0
    fi
    lock_state_dir || return 1
    if add_firmware_entry "$esp"; then
        msg "added the firmware boot entry \"$LABEL\""
    else
        err "warning: adding the firmware boot entry \"$LABEL\" failed: the next package install" \
            "or update tries again"
    fi
}

# Check this system. When it meets the requirements, record it as set up,
# then build the recovery and install it.
cmd_setup() {
    local rc=0
    if ! run_checks all install; then
        err "nothing installed: run sudo arch-recovery setup again after the fixes"
        return 1
    fi
    prepare_state_dir && lock_state_dir && touch "$STATE_DIR/set-up" || return 1
    rebuild || rc=1
    # The default entry of the image on the ESP, also when the build or only
    # its firmware entry failed. A failed check leaves no record, also when
    # the removal fails: the next transaction would build again.
    if ! check_installed all; then
        remove_recovery && err "removed the recovery again: run sudo arch-recovery setup after the fix"
        clear_state
        return 1
    fi
    (( rc == 0 )) || return 1
    msg "set up: start the recovery with \"$LABEL\" in the boot menu or with" \
        "systemctl reboot --boot-loader-entry=$IMAGE_FILE"
}

# Check this system and show the state of the recovery. Changes nothing.
cmd_check() {
    local rc=0 esp reason nums
    run_checks all || rc=1
    if is_set_up; then
        msg "set up"
    else
        msg "$NOT_SET_UP"
    fi
    reason=$(build_reason)
    if [[ -z $reason ]]; then
        msg "the image is up to date"
    else
        msg "the image needs a build: $reason"
    fi
    esp=$(find_esp) || return "$rc"
    if [[ -f $esp/$ESP_IMAGE ]]; then
        msg "on the ESP: $esp/$ESP_IMAGE"
    else
        msg "not on the ESP: $esp/$ESP_IMAGE"
    fi
    is_uefi || return "$rc"
    if ! nums=$(firmware_entries "$esp"); then
        err "the firmware boot entries cannot be read"
    elif [[ -n $nums ]]; then
        msg "firmware boot entry \"$LABEL\": Boot${nums//$'\n'/, Boot}"
    else
        msg "no firmware boot entry \"$LABEL\""
    fi
    return "$rc"
}

# Remove the recovery and empty the state directory. The package stays.
cmd_remove() {
    local rc=0
    remove_recovery || rc=1
    clear_state || rc=1
    (( rc != 0 )) || msg "removed the recovery: sudo arch-recovery setup installs it again"
    return "$rc"
}

cmd_rebuild() {
    local rc=0
    if ! is_set_up; then
        err "$NOT_SET_UP"
        return 1
    fi
    run_checks build install || return 1
    rebuild || rc=1
    check_installed build || rc=1
    return "$rc"
}

# Packages of the transaction on stdin
cmd_hook_update() {
    local reason rc=0
    local -a targets
    mapfile -t targets
    if ! is_set_up; then
        hint_setup "${targets[@]}"
        return 0
    fi
    # A build replaces the image on the ESP: its default entry follows the
    # install
    reason=$(build_reason "${targets[@]}")
    run_checks hook "${reason:+install}" || rc=$?
    if (( rc != 0 )); then
        # A due build waits for a transaction that passes the checks
        [[ -z $reason ]] || { lock_state_dir && touch "$STATE_DIR/pending"; }
        err "the recovery stays as it is until these checks pass"
        return 1
    fi
    if [[ -z $reason ]]; then
        retry_firmware_entry
        return
    fi
    msg "rebuild: $reason"
    rebuild || rc=$?
    check_installed hook || rc=1
    (( rc != 1 ))
}

cmd_hook_remove() {
    remove_recovery
    rm -rf -- "$STATE_DIR"
}

main() {
    local cmd=${1-}
    local -a targets
    case $cmd in
        help | -h | --help) usage; return 0 ;;
        setup | check | rebuild | remove | hook-update | hook-remove) require_root || return 1 ;;
        *) usage >&2; return 2 ;;
    esac
    # Only the booted installed system changes its recovery: a booted
    # snapshot or a container (the recovery's chroot) is another system.
    # hook-update reads the packages that pacman writes to it, else that
    # write can fail.
    if booted_snapshot; then
        [[ $cmd != hook-update ]] || cat > /dev/null
        err "the root is an overlay (booted snapshot): the recovery of the installed system stays as it is"
        [[ $cmd == hook-* ]]
        return
    fi
    # Removing the package in a container still removes the recovery: no
    # later hook would
    if in_container && [[ $cmd != hook-remove ]]; then
        if [[ $cmd != hook-update ]]; then
            err "running in a container: run arch-recovery on the booted system"
            return 1
        fi
        mapfile -t targets
        if ! is_set_up; then
            hint_setup "${targets[@]}"
        elif lock_state_dir && touch "$STATE_DIR/pending"; then
            msg "not building in a container: the next package install or update on the" \
                "booted system builds the recovery"
        fi
        return 0
    fi
    "cmd_${cmd//-/_}"
}
