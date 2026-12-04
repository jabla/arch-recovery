# The host command: build the recovery, install it on the ESP, remove it.
# shellcheck shell=bash

usage() {
    cat <<EOF
Usage: arch-recovery <command>

Commands:
  rebuild   build the recovery image and install it on the ESP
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

# Build the addon for the kernel command line $2 in the work directory,
# sign it and install it on the ESP at $1
install_addon() {
    local esp=$1 cmdline=$2 addon=$WORK/root.addon.efi
    ukify build --cmdline="$cmdline" --output="$addon" >/dev/null &&
        sign_if_wanted "$addon" &&
        esp_copy "$addon" "$esp/$ESP_ADDON" &&
        printf '%s\n' "$cmdline" > "$STATE_DIR/cmdline"
}

# The ID of systemd-boot's default entry on the ESP at $1, from the
# top-level objects of "bootctl list --json=short": the one with
# "isDefault":true
default_boot_entry() {
    local token depth=0 id='' default=''
    while IFS= read -r token; do
        case $token in
            '[' | '{')
                depth=$(( depth + 1 ))
                ;;
            ']' | '}')
                if (( depth == 2 )); then
                    if [[ -n $default ]]; then
                        printf '%s\n' "$id"
                        return 0
                    fi
                    id='' default=''
                fi
                depth=$(( depth - 1 ))
                ;;
            '"id":"'*)
                if (( depth == 2 )); then
                    id=${token#'"id":"'}
                    id=${id%'"'}
                fi
                ;;
            '"isDefault":true')
                (( depth != 2 )) || default=1
                ;;
        esac
    done < <(bootctl --esp-path="$1" list --json=short --no-pager 2>/dev/null |
        grep -oE '"([^"\\]|\\.)*"(:("([^"\\]|\\.)*"|[-+.0-9A-Za-z]+))?|[][{}]')
    return 1
}

# Warn when systemd-boot on the ESP at $1 boots the recovery by default, as
# bootctl lists the entries: it lists those with a sort key first, so the
# recovery comes before boot loader entries without one (archinstall's
# without unified kernel images) unless loader.conf names a default
warn_default_entry() {
    [[ $(default_boot_entry "$1") == "$IMAGE_FILE" ]] || return 0
    err "warning: systemd-boot boots the recovery by default"
    err "to keep another entry the default, add a line \"default <ID>\" with its ID from" \
        "\"bootctl list\" to $1/loader/loader.conf"
}

# Build the image and install it with its addon and firmware entry.
# Returns 0 when done, 1 when it failed, 2 when the build has to wait for
# another package install or update ("pending").
rebuild() {
    local esp kver cmdline image
    if booted_snapshot; then
        msg "the root is an overlay (booted snapshot), the recovery stays as it is"
        return 2
    fi
    prepare_state_dir && lock_state_dir || return 1
    touch "$STATE_DIR/pending"
    if in_container; then
        msg "not building in a container: the next package install or update" \
            "on the booted system builds the recovery"
        return 2
    fi
    if ! is_uefi; then
        msg "not booted with UEFI: the next package install or update after a UEFI boot" \
            "builds the recovery"
        return 2
    fi
    if ! esp=$(find_esp); then
        msg "no ESP is mounted: the next package install or update builds the recovery"
        return 2
    fi
    if ! kver=$(pick_kernel); then
        if in_chroot; then
            msg "more than one kernel in this chroot: the next package install or update" \
                "on the booted system builds the recovery"
        else
            msg "the running kernel $(uname -r) is no longer installed: the next package" \
                "install or update after a reboot builds the recovery"
        fi
        return 2
    fi
    if ! cmdline=$(recovery_cmdline); then
        err "the root file system of this system was not found"
        return 1
    fi
    new_workdir || return 1
    image=$WORK/$IMAGE_FILE
    msg "building the recovery with kernel $kver"
    if ! build_image "$kver" "$image" || ! image_inputs "$image" > "$WORK/inputs"; then
        err "the build failed, the recovery keeps its current image"
        return 1
    fi
    if ! sign_if_wanted "$image" || ! esp_copy "$image" "$esp/$ESP_IMAGE" ||
        ! install_addon "$esp" "$cmdline"; then
        err "installing the recovery on the ESP at $esp failed"
        return 1
    fi
    mv -f "$image" "$STATE_DIR/$IMAGE_FILE" && mv -f "$WORK/inputs" "$STATE_DIR/inputs" ||
        return 1
    # The mark of the firmware entry replaces the mark of the build: should
    # this run stop before the entry is in place, the next package install or
    # update adds it
    touch "$STATE_DIR/firmware-pending" || return 1
    rm -f "$STATE_DIR/pending"
    msg "installed $esp/$ESP_IMAGE ($(du -h --apparent-size "$esp/$ESP_IMAGE" | cut -f1))"
    warn_default_entry "$esp"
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
    if booted_snapshot || in_container || ! is_uefi || ! esp=$(find_esp); then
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

# Install a new addon when the root, the LUKS device or the keymap changed
# since the last install
update_addon() {
    local esp cmdline
    if booted_snapshot || in_container || ! is_uefi; then
        return 0
    fi
    esp=$(find_esp) && cmdline=$(recovery_cmdline) || return 0
    if [[ -f $esp/$ESP_ADDON && $cmdline == "$(cat "$STATE_DIR/cmdline" 2>/dev/null)" ]]; then
        return 0
    fi
    lock_state_dir && new_workdir || return 1
    msg "new kernel command line of the recovery: $cmdline"
    if ! install_addon "$esp" "$cmdline"; then
        err "installing the addon on the ESP at $esp failed"
        return 1
    fi
}

cmd_rebuild() {
    rebuild || return 1
}

# Packages of the transaction on stdin
cmd_hook_update() {
    local reason rc=0
    local -a targets
    mapfile -t targets
    # In a booted snapshot the state directory is empty (its subvolume is not
    # in the snapshot), so build_reason would always say "no image yet"
    if booted_snapshot; then
        rebuild
        return 0
    fi
    reason=$(build_reason "${targets[@]}")
    if [[ -z $reason ]]; then
        update_addon || rc=1
        retry_firmware_entry || rc=1
        return "$rc"
    fi
    msg "rebuild: $reason"
    rebuild
    (( $? != 1 ))
}

cmd_hook_remove() {
    local esp
    if booted_snapshot; then
        msg "the root is an overlay (booted snapshot), the recovery of the installed system stays"
        return 0
    fi
    if esp=$(find_esp); then
        esp_remove "$esp" ||
            err "removing $esp/$ESP_IMAGE and its .extra.d directory failed: remove them by hand"
    else
        err "no ESP is mounted: remove $ESP_IMAGE and its .extra.d directory from it by hand"
    fi
    # The entries are found by the mounted ESP's partition
    if is_uefi && ! { [[ -n $esp ]] && remove_firmware_entries "$esp"; }; then
        err "the firmware boot entry \"$LABEL\" was not removed: delete it with" \
            "efibootmgr -b <number> -B, efibootmgr lists its number"
    fi
    rm -rf -- "$STATE_DIR"
}

main() {
    case ${1-} in
        rebuild) require_root && cmd_rebuild ;;
        hook-update) require_root && cmd_hook_update ;;
        hook-remove) require_root && cmd_hook_remove ;;
        help | -h | --help) usage ;;
        *) usage >&2; return 2 ;;
    esac
}
