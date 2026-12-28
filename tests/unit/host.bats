#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
    fake_uki_boot
    fake_set_up
}

# No image built
no_build() {
    run ! called '^mkinitcpio '
}

# The files below $FAKE and the state directory with their checksums
fake_files() {
    find "$FAKE" "$STATE_DIR" -type f -exec cksum {} + | sort
}

@test "rebuild: image on the ESP, firmware entry, state without a copy of the image" {
    run rebuild
    [ "$status" -eq 0 ]
    [[ $output == *"building the recovery with kernel 7.3.6-arch1-1"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ ! -e "$STATE_DIR/$IMAGE_FILE" ]
    [ "$(cat "$STATE_DIR/cmdline")" = "quiet root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@ vconsole.keymap=us" ]
    [ "$(cat "$STATE_DIR/inputs")" = "$(printf '%s\n' bash filesystem fzf kmscon systemd ttf-dejavu)" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ ! -e "$STATE_DIR/pending" ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
    [ -z "$(find "$STATE_DIR" -name '.work.*')" ]
}

@test "rebuild: signs the image before it reaches the ESP (sbctl has keys)" {
    fake_sbctl_keys
    run rebuild
    [ "$status" -eq 0 ]
    [ "$(tail -n1 "$ESP/$ESP_IMAGE")" = signed ]
    # signed in the work directory, the ESP gets a signed copy
    called "^sbctl sign $STATE_DIR/\.work\.[^/]+/$IMAGE_FILE\.signed\$"
    run ! called "^sbctl sign $ESP/"
}

@test "rebuild: a failed signature with Secure Boot off installs the unsigned image" {
    fake_installed
    fake_sbctl_keys
    touch "$FAKE/sbctl-sign-fails"
    run rebuild
    [ "$status" -eq 0 ]
    [[ $output == *"warning: sbctl did not sign the recovery"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ ! -e "$STATE_DIR/pending" ]
}

@test "rebuild: a failed signature with Secure Boot on keeps the current image and stays pending" {
    fake_installed
    fake_sbctl_keys
    fake_secure_boot 1
    touch "$FAKE/sbctl-sign-fails"
    run rebuild
    [ "$status" -eq 1 ]
    [[ $output == *"installing the recovery on the ESP at $ESP failed"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    [ -f "$STATE_DIR/pending" ]
}

@test "rebuild: the command line in the image, the addon of an older version goes" {
    fake_installed
    run rebuild
    [ "$status" -eq 0 ]
    called "--cmdline $STATE_DIR/\.work\.[^/]+/cmdline "
    [ "$(cat "$STATE_DIR/cmdline")" = "quiet root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@ vconsole.keymap=us" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d" ]
    # Other addons are the user's
    fake_installed
    touch "$ESP/$ESP_IMAGE.extra.d/console.addon.efi"
    run rebuild
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d/root.addon.efi" ]
    [ -f "$ESP/$ESP_IMAGE.extra.d/console.addon.efi" ]
}

@test "rebuild: a failed build keeps the current image and stays pending" {
    fake_installed
    touch "$FAKE/mkinitcpio-fails"
    run rebuild
    [ "$status" -eq 1 ]
    [[ $output == *"the build failed, the recovery keeps its current image"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    [ -f "$STATE_DIR/pending" ]
}

@test "rebuild: waits for a reboot when the running kernel is gone" {
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    run rebuild
    [ "$status" -eq 2 ]
    [[ $output == *"the running kernel 7.3.6-arch1-1 is no longer installed"* ]]
    [ -f "$STATE_DIR/pending" ]
    no_build
}

@test "cmd_rebuild: the checks come first, the running kernel included" {
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    run cmd_rebuild
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: the running kernel 7.3.6-arch1-1 is not installed: reboot first, then run setup again" ]
    no_build
    [ ! -e "$ESP/$ESP_IMAGE" ]
}

@test "cmd_rebuild: not set up: the hint, nothing built" {
    rm "$STATE_DIR/set-up"
    run cmd_rebuild
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: $NOT_SET_UP" ]
    no_build
    run ! called '^(bootctl|efibootmgr) '
}

@test "cmd_rebuild: fails when only the firmware entry fails, the image is installed" {
    rm "$FAKE/nvram"
    run cmd_rebuild
    [ "$status" -eq 1 ]
    [[ $output == *"installed $ESP/$ESP_IMAGE"* ]]
    [[ $output == *"adding the firmware boot entry \"$LABEL\" failed: the next package install or update tries again" ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ ! -e "$STATE_DIR/pending" ]
    run cmd_hook_update <<< fzf
    [ "$status" -eq 1 ]
}

# The firmware refuses new entries (the stub finds no partition to create one on)
refuse_entries() {
    mv "$FAKE/partitions" "$FAKE/partitions.ok"
}

accept_entries() {
    mv "$FAKE/partitions.ok" "$FAKE/partitions"
}

@test "hook-update: a failed firmware entry is tried again with the image up to date, then no more" {
    local order
    order=$(sed -n 's/^BootOrder: //p' "$FAKE/nvram")
    refuse_entries
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"adding the firmware boot entry \"$LABEL\" failed: the next package install or update tries again" ]]
    [ -f "$STATE_DIR/firmware-pending" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    # the next transaction changes no input of the image
    accept_entries
    : > "$CALLS"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: added the firmware boot entry \"$LABEL\"" ]
    no_build
    [ ! -e "$STATE_DIR/firmware-pending" ]
    [ "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" = 1000 ]
    [ "$(sed -n 's/^BootOrder: //p' "$FAKE/nvram")" = "$order,1000" ]
    # an entry deleted later stays deleted
    efibootmgr -q --bootnum 1000 --delete-bootnum
    : > "$CALLS"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run ! called '^efibootmgr'
}

@test "hook-update: an entry that BootOrder lacks keeps the mark until the retry appends it" {
    local order
    order=$(sed -n 's/^BootOrder: //p' "$FAKE/nvram")
    # A number without a Boot#### variable: efibootmgr refuses the new BootOrder
    sed -i 's/^BootOrder: .*/&,00FF/' "$FAKE/nvram"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"adding the firmware boot entry \"$LABEL\" failed: the next package install or update tries again" ]]
    [ "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" = 1000 ]
    [ -f "$STATE_DIR/firmware-pending" ]
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"arch-recovery: warning: adding the firmware boot entry \"$LABEL\" failed: the next package install or update tries again" ]]
    [ -f "$STATE_DIR/firmware-pending" ]
    sed -i "s/^BootOrder: .*/BootOrder: $order/" "$FAKE/nvram"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: added the firmware boot entry \"$LABEL\"" ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
    [ "$(sed -n 's/^BootOrder: //p' "$FAKE/nvram")" = "$order,1000" ]
    [ "$(grep -c -- '--create-only' "$CALLS")" -eq 1 ]
}

@test "hook-update: a failed retry warns without failing the hook and keeps the mark, one try per run" {
    fake_installed
    touch "$STATE_DIR/firmware-pending"
    refuse_entries
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"arch-recovery: warning: adding the firmware boot entry \"$LABEL\" failed: the next package install or update tries again" ]]
    [ -f "$STATE_DIR/firmware-pending" ]
    [ "$(grep -c -- '--create-only' "$CALLS")" -eq 1 ]
    no_build
}

@test "hook-update: a new keymap and the retried firmware entry in one run" {
    fake_installed
    touch "$STATE_DIR/firmware-pending"
    sed -i 's/^KEYMAP=.*/KEYMAP=de-latin1/' "$VCONSOLE_CONF"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: the command line changed"* ]]
    [[ $(cat "$STATE_DIR/cmdline") == *"vconsole.keymap=de-latin1" ]]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
}

@test "hook-update: not set up: nothing, the hint when arch-recovery is among the packages" {
    rm -r "$STATE_DIR"
    run cmd_hook_update <<< $'tree\nfzf'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run cmd_hook_update <<< $'fzf\narch-recovery'
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: installed but not set up: run sudo arch-recovery setup" ]
    run ! called '^(mkinitcpio|ukify|bootctl|efibootmgr|snapper|sbctl) '
    [ ! -e "$STATE_DIR" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
}

@test "hook-update: not set up, the recovery of an older version stays as it is" {
    fake_installed
    rm "$STATE_DIR/set-up"
    run cmd_hook_update <<< $'fzf\narch-recovery'
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: $NOT_SET_UP" ]
    no_build
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
}

@test "hook-update: a failed check keeps the recovery and fails the hook, a due build stays pending" {
    fake_installed
    rm "$FAKE/snapper-configs"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf 'arch-recovery: %s\n' "failed: Snapper is not installed: install snapper, then run sudo snapper -c root create-config / and sudo systemctl enable --now snapper-timeline.timer snapper-cleanup.timer" \
        "the recovery stays as it is until these checks pass")" ]
    [ ! -e "$STATE_DIR/pending" ]
    run cmd_hook_update <<< fzf
    [ "$status" -eq 1 ]
    [ -f "$STATE_DIR/pending" ]
    no_build
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    # fixed: the next transaction builds
    cp "$FIXTURES/ai45-snapper/snapper-list-configs.json" "$FAKE/snapper-configs"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: a build is pending"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
}

@test "hook-update: fails without UEFI or a mounted ESP, the recovery stays" {
    fake_installed
    touch "$STATE_DIR/firmware-pending"
    # Not checked without the ESP: the recovery as the default
    cp "$FIXTURES/ai45-snapper/bootctl-preview-default-var-recovery.json" "$FAKE/bootctl-list.json"
    rm "$FAKE/esp-mounted"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"failed: no ESP is mounted: "* ]]
    run ! called '^(efibootmgr|bootctl .*list)'
    touch "$FAKE/esp-mounted"
    cp "$FIXTURES/ai45-snapper/bootctl-preview.json" "$FAKE/bootctl-list.json"
    rm -r "$SYS_EFI"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf 'arch-recovery: %s\n' "failed: not booted with UEFI" \
        "the recovery stays as it is until these checks pass")" ]
    run ! called '^efibootmgr'
    [ -f "$STATE_DIR/firmware-pending" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
}

@test "hook-update: without a build the recovery as the default fails the hook, the recovery stays" {
    fake_installed
    ensure_firmware_entry "$ESP"
    cp "$FIXTURES/ai45-snapper/bootctl-preview-default-var-recovery.json" "$FAKE/bootctl-list.json"
    fake_loader_var LoaderEntryDefault arch-recovery.efi
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf 'arch-recovery: %s\n' "failed: systemd-boot would start the recovery by default: run sudo bootctl set-default ''" \
        "the recovery stays as it is until these checks pass")" ]
    [ ! -e "$STATE_DIR/pending" ]
    no_build
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ -f "$STATE_DIR/set-up" ]
}

@test "hook-update: a build checks the default entry after the install, the new image stays" {
    fake_installed
    cp "$FIXTURES/ai45-snapper/bootctl-preview-default-var-recovery.json" "$FAKE/bootctl-list.json"
    fake_loader_var LoaderEntryDefault arch-recovery.efi
    run cmd_hook_update <<< fzf
    [ "$status" -eq 1 ]
    [[ $output == *"rebuild: fzf changed"* ]]
    [ "${lines[-1]}" = "arch-recovery: failed: systemd-boot would start the recovery by default: run sudo bootctl set-default ''" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ -f "$STATE_DIR/set-up" ]
    # Up to date: the next transaction builds nothing and fails the check again
    [ ! -e "$STATE_DIR/pending" ]
    : > "$CALLS"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"failed: systemd-boot would start the recovery by default: "* ]]
    no_build
}

@test "hook-update: no default check during a one-shot boot, also after a build" {
    fake_installed
    fake_oneshot arch-recovery.efi
    cp "$FIXTURES/ai45-snapper/bootctl-preview-oneshot.json" "$FAKE/bootctl-list.json"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    [ -f "$STATE_DIR/set-up" ]
    run cmd_hook_update <<< fzf
    [ "$status" -eq 0 ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    run ! called '^bootctl .*list'
}

@test "hook-update: an error when bootctl cannot tell the default entry, the recovery stays" {
    fake_installed
    cp "$FIXTURES/ai45-snapper/bootctl-preview-not-uki.json" "$FAKE/bootctl-list.json"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf 'arch-recovery: %s\n' "failed: bootctl lists no recovery entry, so the default boot entry cannot be checked: run sudo arch-recovery rebuild" \
        "the recovery stays as it is until these checks pass")" ]
    [ ! -e "$STATE_DIR/pending" ]
    rm "$FAKE/bootctl-list.json"
    echo 1 > "$FAKE/bootctl-list.rc"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"failed: the default boot entry cannot be checked: see sudo bootctl list"* ]]
    no_build
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    [ -f "$STATE_DIR/set-up" ]
}

@test "rebuild: a run that stops before the firmware entry leaves its mark, the next transaction adds it" {
    # shellcheck disable=SC2329 # called by the library
    ensure_firmware_entry() { kill -KILL "$BASHPID"; }
    run rebuild
    [ "$status" -eq 137 ]
    [[ $output == *"installed $ESP/$ESP_IMAGE"* ]]
    [ ! -e "$STATE_DIR/pending" ]
    [ -f "$STATE_DIR/firmware-pending" ]
    # shellcheck source=/dev/null
    . "$REPO/lib/firmware.sh"
    : > "$CALLS"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: added the firmware boot entry \"$LABEL\"" ]
    no_build
    [ ! -e "$STATE_DIR/firmware-pending" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
}

@test "rebuild: adding the firmware entry removes the mark of an earlier failure" {
    refuse_entries
    run rebuild
    [ "$status" -eq 1 ]
    [ -f "$STATE_DIR/firmware-pending" ]
    accept_entries
    run rebuild
    [ "$status" -eq 0 ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
}

@test "hook-update: builds when there is no image yet" {
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: no image yet"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
}

@test "hook-update: no build for packages the image is not made of" {
    fake_installed
    run cmd_hook_update <<< $'tree\nhtop'
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    no_build
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
}

@test "hook-update: builds when an input package changed" {
    fake_installed
    run cmd_hook_update <<< $'tree\nfzf'
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: fzf changed"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    # The copy of an older version goes
    [ ! -e "$STATE_DIR/$IMAGE_FILE" ]
}

@test "hook-update: a kernel update waits for the reboot, the next transaction builds" {
    fake_installed
    echo linux >> "$STATE_DIR/inputs"
    rm -r "$MODULES_DIR/7.3.6-arch1-1"
    fake_kernel 7.3.7-arch1-1
    run cmd_hook_update <<< linux
    [ "$status" -eq 0 ]
    [[ $output == *"no longer installed"* ]]
    [ -f "$STATE_DIR/pending" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    # after the reboot
    echo 7.3.7-arch1-1 > "$FAKE/uname-r"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: a build is pending"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.7-arch1-1" ]
    [ ! -e "$STATE_DIR/pending" ]
}

@test "hook-update: with kernel-modules-hook a kernel update also waits for the reboot" {
    fake_installed
    echo linux >> "$STATE_DIR/inputs"
    # the update: the new kernel, the running one copied back without owner
    sed -i '/7.3.6-arch1-1\/vmlinuz/d' "$FAKE/owners"
    fake_kernel 7.3.7-arch1-1
    run cmd_hook_update <<< linux
    [ "$status" -eq 0 ]
    [[ $output == *"no longer installed"* ]]
    [ -f "$STATE_DIR/pending" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    # after the reboot
    echo 7.3.7-arch1-1 > "$FAKE/uname-r"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: a build is pending"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.7-arch1-1" ]
    [ ! -e "$STATE_DIR/pending" ]
}

@test "hook-update: a failed build fails the hook" {
    touch "$FAKE/mkinitcpio-fails"
    run cmd_hook_update <<< fzf
    [ "$status" -eq 1 ]
}

@test "hook-update: a new keymap rebuilds the image" {
    fake_installed
    sed -i 's/^KEYMAP=.*/KEYMAP=de-latin1/' "$VCONSOLE_CONF"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: the command line changed"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [[ $(cat "$STATE_DIR/cmdline") == *"vconsole.keymap=de-latin1" ]]
}

@test "hook-update: an image missing from the ESP is installed again with its firmware entry" {
    fake_installed
    rm -r "$ESP/EFI/Linux"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: $ESP/$ESP_IMAGE is missing"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
}

@test "rebuild keeps and hook-remove deletes a firmware entry with optional data" {
    sed -i 's/^BootOrder: .*/&,0007/' "$FAKE/nvram"
    printf 'Boot0007* %s\tHD(1,GPT,a329698d-7f43-42b6-b6cd-86cfaf5b1f50,0x800,0x200000)/\\EFI\\Linux\\arch-recovery.efiRC\n    data: 52 43\n' \
        "$LABEL" >> "$FAKE/nvram"
    cp "$FAKE/nvram" "$FAKE/nvram.before"
    run rebuild
    [ "$status" -eq 0 ]
    run ! called '--create-only|--bootorder'
    cmp "$FAKE/nvram" "$FAKE/nvram.before"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    called '^efibootmgr -q --bootnum 0007 --delete-bootnum$'
    cmp "$FAKE/nvram" "$FIXTURES/ai45-snapper/efibootmgr-v.txt"
}

@test "firmware that stores the full device path: one entry, kept by the next build, removed" {
    echo 'PciRoot(0x0)/Pci(0x4,0x0)/' > "$FAKE/device-path"
    run rebuild
    [ "$status" -eq 0 ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
    grep -qF "Boot1000* $LABEL"$'\t''PciRoot(0x0)/Pci(0x4,0x0)/HD(1,GPT,' "$FAKE/nvram"
    run rebuild
    [ "$status" -eq 0 ]
    [ "$(grep -c -- '--create-only' "$CALLS")" -eq 1 ]
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    called '^efibootmgr -q --bootnum 1000 --delete-bootnum$'
    cmp "$FAKE/nvram" "$FIXTURES/ai45-snapper/efibootmgr-v.txt"
}

@test "hook-remove: image, the addon of an older version, firmware entry and state are gone" {
    fake_installed
    ensure_firmware_entry "$ESP"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ "$(grep -c '^Boot' "$FAKE/nvram")" -eq "$(grep -c '^Boot' "$FIXTURES/ai45-snapper/efibootmgr-v.txt")" ]
    [ ! -e "$STATE_DIR" ]
}

@test "hook-remove: also without an image in the state directory" {
    fake_installed
    ensure_firmware_entry "$ESP"
    rm -r "$STATE_DIR"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
}

@test "hook-remove: without UEFI the files go, the firmware is not touched" {
    fake_installed
    rm -r "$SYS_EFI"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$STATE_DIR" ]
    run ! called '^efibootmgr'
}

@test "hook-remove: says what is left when no ESP is mounted, the firmware entry too" {
    fake_installed
    rm "$FAKE/esp-mounted"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [[ $output == *"no ESP is mounted: remove $ESP_IMAGE from it by hand"* ]]
    [[ $output == *"the firmware boot entry \"$LABEL\" was not removed: delete it with efibootmgr -b <number> -B, efibootmgr lists its number"* ]]
    [ ! -e "$STATE_DIR" ]
    # without UEFI there is no firmware entry
    rm -r "$SYS_EFI"
    run cmd_hook_remove
    [[ $output != *"firmware boot entry"* ]]
}

@test "hook-remove: says how to delete the firmware entry when its removal fails (the recovery's chroot)" {
    fake_installed
    ensure_firmware_entry "$ESP"
    # no device node for the ESP partition
    rm "$FAKE/lsblk-esp"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [[ $output == *"the firmware boot entry \"$LABEL\" was not removed: delete it with efibootmgr -b <number> -B"* ]]
    [ ! -e "$STATE_DIR" ]
}

@test "setup: checks, records, builds and installs, says how to start the recovery" {
    rm -r "$STATE_DIR"
    run cmd_setup
    [ "$status" -eq 0 ]
    [[ ${lines[0]} == "arch-recovery: ok: booted with UEFI" ]]
    [[ $output == *"installed $ESP/$ESP_IMAGE"* ]]
    [ "${lines[-1]}" = "arch-recovery: set up: start the recovery with \"$LABEL\" in the boot menu or with systemctl reboot --boot-loader-entry=arch-recovery.efi" ]
    [ -f "$STATE_DIR/set-up" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
}

@test "setup: a failed check writes nothing" {
    rm -r "$STATE_DIR"
    fake_sdboot 257.9-1-arch
    cp "$FAKE/nvram" "$FAKE/nvram.before"
    run cmd_setup
    [ "$status" -eq 1 ]
    [[ $output == *"failed: systemd-boot 257.9-1-arch on the ESP is older than 260: run sudo bootctl update"* ]]
    [ "${lines[-1]}" = "arch-recovery: nothing installed: run sudo arch-recovery setup again after the fixes" ]
    [ ! -e "$STATE_DIR" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    cmp "$FAKE/nvram" "$FAKE/nvram.before"
    no_build
}

@test "setup: installs the recovery despite warnings" {
    rm -r "$STATE_DIR" "$FAKE/root/etc/kernel"
    cp "$FIXTURES/ai45-type1/proc-cmdline.txt" "$PROC_CMDLINE"
    run cmd_setup
    [ "$status" -eq 0 ]
    [[ $output == *"arch-recovery: warning: a snapshot started from the recovery boots without the kernel parameters zswap.enabled=0 rootfstype=btrfs: "* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
}

@test "setup: takes over the files and the firmware entry of an older version, no second entry" {
    fake_installed
    ensure_firmware_entry "$ESP"
    rm "$STATE_DIR/set-up"
    : > "$CALLS"
    run cmd_setup
    [ "$status" -eq 0 ]
    [ -f "$STATE_DIR/set-up" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" = 1000 ]
    run ! called '--create-only'
}

@test "setup: when set up, the checks, then a build as rebuild does" {
    fake_installed
    run cmd_setup
    [ "$status" -eq 0 ]
    [[ ${lines[0]} == "arch-recovery: ok: booted with UEFI" ]]
    [[ $output == *"building the recovery with kernel 7.3.6-arch1-1"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
}

@test "setup: a failed build keeps the record, the next transaction builds" {
    rm -r "$STATE_DIR"
    touch "$FAKE/mkinitcpio-fails"
    run cmd_setup
    [ "$status" -eq 1 ]
    [[ $output == *"the build failed"* ]]
    [ -f "$STATE_DIR/set-up" ]
    [ -f "$STATE_DIR/pending" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    rm "$FAKE/mkinitcpio-fails"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: no image yet"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
}

@test "setup: removes the recovery again when systemd-boot would start it by default" {
    rm -r "$STATE_DIR"
    cp "$FIXTURES/container/bootctl-preview-type1.json" "$FAKE/bootctl-list.json"
    run cmd_setup
    [ "$status" -eq 1 ]
    [[ $output == *"skipped: the default boot entry is checked with the recovery on the ESP"* ]]
    [[ $output == *"installed $ESP/$ESP_IMAGE"* ]]
    [ "$(printf '%s\n' "${lines[@]: -2}")" = "$(printf 'arch-recovery: %s\n' \
        "failed: systemd-boot would start the recovery by default: add a line \"default <ID>\" to $ESP/loader/loader.conf, with the ID of this system's entry from bootctl list" \
        "removed the recovery again: run sudo arch-recovery setup after the fix")" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ -z "$(ls -A "$STATE_DIR")" ]
}

@test "setup: a failed check leaves no record, also when the removal fails" {
    rm -r "$STATE_DIR"
    cp "$FIXTURES/container/bootctl-preview-type1.json" "$FAKE/bootctl-list.json"
    # shellcheck disable=SC2329 # called by the library
    remove_firmware_entries() { return 1; }
    run cmd_setup
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "arch-recovery: the firmware boot entry \"$LABEL\" was not removed: delete it with efibootmgr -b <number> -B, efibootmgr lists its number" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ -z "$(ls -A "$STATE_DIR")" ]
    : > "$CALLS"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    no_build
}

@test "setup: a one-shot boot that starts during the build fails the check after the install" {
    rm -r "$STATE_DIR"
    # shellcheck disable=SC2329 # called by the library
    build_image() {
        fake_oneshot arch-linux.efi
        echo "image with kernel $1" > "$2"
    }
    run cmd_setup
    [ "$status" -eq 1 ]
    [ "$(printf '%s\n' "${lines[@]: -2}")" = "$(printf 'arch-recovery: %s\n' \
        "failed: a one-shot boot is pending: reboot first or clear it with sudo bootctl set-oneshot ''" \
        "removed the recovery again: run sudo arch-recovery setup after the fix")" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ -z "$(ls -A "$STATE_DIR")" ]
    run ! called '^bootctl .*list'
}

@test "setup: the default check after the install also takes out the recovery of an older version" {
    fake_installed
    rm "$STATE_DIR/set-up"
    ensure_firmware_entry "$ESP"
    cp "$FIXTURES/ai45-snapper/bootctl-preview-default-var-recovery.json" "$FAKE/bootctl-list.json"
    fake_loader_var LoaderEntryDefault arch-recovery.efi
    run cmd_setup
    [ "$status" -eq 1 ]
    [[ $output == *"installed $ESP/$ESP_IMAGE"* ]]
    [ "${lines[-1]}" = "arch-recovery: removed the recovery again: run sudo arch-recovery setup after the fix" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ -z "$(ls -A "$STATE_DIR")" ]
}

@test "hook-update: after a failed build of setup the hook checks the default entry after the install" {
    local type1="failed: systemd-boot would start the recovery by default: add a line \"default <ID>\" to $ESP/loader/loader.conf, with the ID of this system's entry from bootctl list"
    rm -r "$STATE_DIR"
    cp "$FIXTURES/container/bootctl-preview-type1.json" "$FAKE/bootctl-list.json"
    touch "$FAKE/mkinitcpio-fails"
    run cmd_setup
    [ "$status" -eq 1 ]
    [ -f "$STATE_DIR/set-up" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    rm "$FAKE/mkinitcpio-fails"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"rebuild: no image yet"* ]]
    [ "${lines[-1]}" = "arch-recovery: $type1" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    : > "$CALLS"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"$type1"* ]]
    no_build
}

@test "cmd_rebuild: checks the default entry after the install, the recovery stays" {
    cp "$FIXTURES/container/bootctl-preview-type1.json" "$FAKE/bootctl-list.json"
    run cmd_rebuild
    [ "$status" -eq 1 ]
    [[ ${lines[-1]} == "arch-recovery: failed: systemd-boot would start the recovery by default: "* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ -f "$STATE_DIR/set-up" ]
}

@test "an image that bootctl does not list: the hook fails without a build, a build replaces it" {
    # bootctl lists the image that the build makes
    # shellcheck disable=SC2329 # called by the library
    build_image() {
        cp "$FIXTURES/ai45-snapper/bootctl-preview.json" "$FAKE/bootctl-list.json"
        echo "image with kernel $1" > "$2"
    }
    fake_installed
    cp "$FIXTURES/ai45-snapper/bootctl-preview-not-uki.json" "$FAKE/bootctl-list.json"
    run cmd_hook_update <<< tree
    [ "$status" -eq 1 ]
    [[ $output == *"failed: bootctl lists no recovery entry, so the default boot entry cannot be checked: run sudo arch-recovery rebuild"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    # A due build, rebuild and setup each replace it
    run cmd_hook_update <<< fzf
    [ "$status" -eq 0 ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    fake_installed
    cp "$FIXTURES/ai45-snapper/bootctl-preview-not-uki.json" "$FAKE/bootctl-list.json"
    run cmd_rebuild
    [ "$status" -eq 0 ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    fake_installed
    cp "$FIXTURES/ai45-snapper/bootctl-preview-not-uki.json" "$FAKE/bootctl-list.json"
    run cmd_setup
    [ "$status" -eq 0 ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -f "$STATE_DIR/set-up" ]
}

@test "check: the checks and the state of the recovery, nothing changes" {
    local before
    fake_installed
    ensure_firmware_entry "$ESP"
    before=$(fake_files)
    : > "$CALLS"
    run cmd_check
    [ "$status" -eq 0 ]
    [[ ${lines[0]} == "arch-recovery: ok: booted with UEFI" ]]
    [ "$(printf '%s\n' "${lines[@]: -4}")" = "$(printf 'arch-recovery: %s\n' "set up" "the image is up to date" \
        "on the ESP: $ESP/$ESP_IMAGE" "firmware boot entry \"$LABEL\": Boot1000")" ]
    [ "$(fake_files)" = "$before" ]
    no_build
    run ! called '^(efibootmgr -q|sbctl sign)'
}

@test "check: not set up, a failed check fails" {
    rm -r "$STATE_DIR"
    run cmd_check
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "${lines[@]: -4}")" = "$(printf 'arch-recovery: %s\n' "$NOT_SET_UP" \
        "the image needs a build: no image yet" "not on the ESP: $ESP/$ESP_IMAGE" \
        "no firmware boot entry \"$LABEL\"")" ]
    [ ! -e "$STATE_DIR" ]
    rm "$FAKE/snapper-configs"
    run cmd_check
    [ "$status" -eq 1 ]
    [[ $output == *"failed: Snapper is not installed"* ]]
}

@test "check: the default entry is skipped before setup" {
    rm -r "$STATE_DIR"
    run cmd_check
    [ "$status" -eq 0 ]
    [[ $output == *"arch-recovery: skipped: the default boot entry is checked with the recovery on the ESP"* ]]
    run ! called '^bootctl .*list'
}

@test "remove: image, addon, firmware entry and the contents of the state directory go, twice" {
    fake_installed
    ensure_firmware_entry "$ESP"
    touch "$STATE_DIR/pending" "$STATE_DIR/firmware-pending"
    run cmd_remove
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: removed the recovery: sudo arch-recovery setup installs it again" ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ -d "$STATE_DIR" ]
    [ -z "$(ls -A "$STATE_DIR")" ]
    run cmd_remove
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: removed the recovery: sudo arch-recovery setup installs it again" ]
}

@test "remove: other addons of the recovery are the user's and stay" {
    fake_installed
    echo console > "$ESP/$ESP_IMAGE.extra.d/console.addon.efi"
    run cmd_remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d/root.addon.efi" ]
    [ "$(cat "$ESP/$ESP_IMAGE.extra.d/console.addon.efi")" = console ]
}

@test "remove: waits for a build that runs, creates no state directory for that" {
    fake_installed
    # A build that holds the lock for a second, then installs its image
    # shellcheck disable=SC2016 # expanded by the inner bash
    flock "$STATE_DIR" bash -c 'touch "$0"; sleep 1; echo "new image" > "$1"' \
        "$BATS_TEST_TMPDIR/locked" "$ESP/$ESP_IMAGE" 3>&- &
    while [[ ! -e $BATS_TEST_TMPDIR/locked ]]; do sleep 0.1; done
    run cmd_remove
    wait
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    rm -r "$STATE_DIR"
    run cmd_remove
    [ "$status" -eq 0 ]
    [ ! -e "$STATE_DIR" ]
}

@test "remove: says what is left and fails" {
    fake_installed
    rm "$FAKE/esp-mounted"
    run cmd_remove
    [ "$status" -eq 1 ]
    [ "$output" = "$(printf 'arch-recovery: %s\n' "no ESP is mounted: remove $ESP_IMAGE from it by hand" \
        "the firmware boot entry \"$LABEL\" was not removed: delete it with efibootmgr -b <number> -B, efibootmgr lists its number")" ]
    [ -z "$(ls -A "$STATE_DIR")" ]
}

@test "main: help and the usage for an unknown command" {
    run main help
    [ "$status" -eq 0 ]
    [[ $output == "Usage: arch-recovery <command>"* ]]
    run main frobnicate
    [ "$status" -eq 2 ]
    [[ $output == "Usage: arch-recovery <command>"* ]]
}

@test "main: check, setup and remove" {
    # shellcheck disable=SC2329 # called by main
    require_root() { :; }
    rm -r "$STATE_DIR"
    run main check
    [ "$status" -eq 0 ]
    [[ $output == *"$NOT_SET_UP"* ]]
    run main setup
    [ "$status" -eq 0 ]
    [ -f "$ESP/$ESP_IMAGE" ]
    run main remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
}

@test "main: the hook commands" {
    # shellcheck disable=SC2329 # called by main
    require_root() { :; }
    run main hook-update <<< tree
    [ "$status" -eq 0 ]
    [ -f "$ESP/$ESP_IMAGE" ]
    run main hook-remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
}

@test "main: in a booted snapshot no command changes anything, the hooks succeed" {
    local cmd before
    local line='arch-recovery: the root is an overlay (booted snapshot): the recovery of the installed system stays as it is'
    # shellcheck disable=SC2329 # called by main
    require_root() { :; }
    fake_installed
    ensure_firmware_entry "$ESP"
    echo overlay > "$FAKE/root-fstype"
    before=$(fake_files)
    : > "$CALLS"
    for cmd in setup check rebuild remove; do
        run main "$cmd"
        [ "$status" -eq 1 ]
        [ "$output" = "$line" ]
    done
    for cmd in hook-update hook-remove; do
        run main "$cmd" <<< fzf
        [ "$status" -eq 0 ]
        [ "$output" = "$line" ]
    done
    [ "$(fake_files)" = "$before" ]
    run ! called '^(mkinitcpio|ukify|efibootmgr|bootctl|sbctl) '
}

@test "main: in a container the commands refuse, the hook marks a build pending or shows the hint, hook-remove removes" {
    local cmd
    # shellcheck disable=SC2329 # called by main
    require_root() { :; }
    fake_installed
    ensure_firmware_entry "$ESP"
    echo systemd-nspawn > "$FAKE/container"
    : > "$CALLS"
    for cmd in setup check rebuild remove; do
        run main "$cmd"
        [ "$status" -eq 1 ]
        [ "$output" = 'arch-recovery: running in a container: run arch-recovery on the booted system' ]
    done
    # Also for packages the image is not made of
    run main hook-update <<< tree
    [ "$status" -eq 0 ]
    [ "$output" = 'arch-recovery: not building in a container: the next package install or update on the booted system builds the recovery' ]
    [ -f "$STATE_DIR/pending" ]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    run ! called '^(mkinitcpio|ukify|efibootmgr|bootctl|sbctl) '
    run main hook-remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ ! -e "$STATE_DIR" ]
    # Without the record of setup nothing is marked, the hint comes with
    # arch-recovery among the packages
    run main hook-update <<< tree
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run main hook-update <<< $'fzf\narch-recovery'
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: $NOT_SET_UP" ]
    [ ! -e "$STATE_DIR" ]
}
