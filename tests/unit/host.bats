#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
}

no_build() {
    run ! called '^(mkinitcpio|ukify) '
}

@test "rebuild: image and addon on the ESP, firmware entry, state (the image built in the state directory)" {
    run rebuild
    [ "$status" -eq 0 ]
    [[ $output == *"building the recovery with kernel 7.3.6-arch1-1"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    cmp "$STATE_DIR/$IMAGE_FILE" "$ESP/$ESP_IMAGE"
    [ "$(cat "$ESP/$ESP_ADDON")" = "addon: root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@ vconsole.keymap=us" ]
    [ "$(cat "$STATE_DIR/cmdline")" = "root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@ vconsole.keymap=us" ]
    [ "$(cat "$STATE_DIR/inputs")" = "$(printf '%s\n' bash filesystem fzf kmscon systemd ttf-dejavu)" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ ! -e "$STATE_DIR/pending" ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
    [ -z "$(find "$STATE_DIR" -name '.work.*')" ]
}

@test "rebuild: signs image and addon before they reach the ESP (Secure Boot on)" {
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/sbctl-status"
    run rebuild
    [ "$status" -eq 0 ]
    [ "$(tail -n1 "$ESP/$ESP_IMAGE")" = signed ]
    [ "$(tail -n1 "$ESP/$ESP_ADDON")" = signed ]
    # signed in the work directory, the ESP gets signed copies
    called "^sbctl sign $STATE_DIR/\.work\.[^/]+/$IMAGE_FILE\$"
    called "^sbctl sign $STATE_DIR/\.work\.[^/]+/root\.addon\.efi\$"
    run ! called "^sbctl sign $ESP/"
}

@test "rebuild: a failed build keeps the current image and stays pending" {
    fake_installed
    touch "$FAKE/mkinitcpio-fails"
    run rebuild
    [ "$status" -eq 1 ]
    [[ $output == *"the build failed, the recovery keeps its current image"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
    [ "$(cat "$STATE_DIR/$IMAGE_FILE")" = "old image" ]
    [ -f "$STATE_DIR/pending" ]
}

@test "rebuild: waits for a mounted ESP" {
    rm "$FAKE/esp-mounted"
    run rebuild
    [ "$status" -eq 2 ]
    [[ $output == *"no ESP is mounted"* ]]
    [ -f "$STATE_DIR/pending" ]
    no_build
    [ -z "$(ls -A "$ESP")" ]
}

@test "rebuild: waits for a reboot when the running kernel is gone" {
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    run rebuild
    [ "$status" -eq 2 ]
    [[ $output == *"the running kernel 7.3.6-arch1-1 is no longer installed"* ]]
    [ -f "$STATE_DIR/pending" ]
    no_build
}

@test "rebuild: waits in a container (the recovery's chroot)" {
    echo systemd-nspawn > "$FAKE/container"
    run rebuild
    [ "$status" -eq 2 ]
    [[ $output == *"not building in a container"* ]]
    [ -f "$STATE_DIR/pending" ]
    no_build
}

@test "rebuild: waits without UEFI" {
    rm -r "$SYS_EFI"
    run rebuild
    [ "$status" -eq 2 ]
    [[ $output == *"not booted with UEFI"* ]]
    [ -f "$STATE_DIR/pending" ]
    no_build
    run ! called '^efibootmgr'
}

@test "rebuild: nothing in a booted snapshot" {
    fake_installed
    echo overlay > "$FAKE/root-fstype"
    run rebuild
    [ "$status" -eq 2 ]
    [[ $output == *"booted snapshot"* ]]
    [ ! -e "$STATE_DIR/pending" ]
    run ! called '^(mkinitcpio|ukify|efibootmgr|bootctl|sbctl) '
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
}

@test "rebuild: warns when bootctl lists the recovery as the default entry (type #1 entries without sort-key)" {
    cp "$FIXTURES/container/bootctl-list-type1.json" "$FAKE/bootctl-list.json"
    run rebuild
    [ "$status" -eq 0 ]
    [[ $output == *"warning: systemd-boot boots the recovery by default"* ]]
    [[ $output == *"to keep another entry the default, add a line \"default <ID>\" with its ID from \"bootctl list\" to $ESP/loader/loader.conf"* ]]
}

@test "rebuild: no default entry warning with a default in loader.conf, a sort-key, the system's own image or no answer" {
    local case
    for case in type1-default type1-sortkey uki; do
        cp "$FIXTURES/container/bootctl-list-$case.json" "$FAKE/bootctl-list.json"
        run rebuild
        [ "$status" -eq 0 ]
        [[ $output != *warning* ]]
    done
    rm "$FAKE/bootctl-list.json"
    run rebuild
    [ "$status" -eq 0 ]
    [[ $output != *warning* ]]
}

@test "rebuild: the warning follows bootctl, not the ESP's files (bootctl set-default, a later sort-key)" {
    mkdir -p "$ESP/loader/entries"
    printf 'title Arch Linux (linux)\nlinux /vmlinuz-linux\n' > "$ESP/loader/entries/a_linux.conf"
    # An EFI variable (bootctl set-default) makes the entry the default
    cp "$FIXTURES/container/bootctl-list-type1-default.json" "$FAKE/bootctl-list.json"
    run rebuild
    [[ $output != *warning* ]]
    # A sort-key that sorts after arch-recovery
    echo 'sort-key zz' >> "$ESP/loader/entries/a_linux.conf"
    cp "$FIXTURES/container/bootctl-list-type1.json" "$FAKE/bootctl-list.json"
    run rebuild
    [[ $output == *warning* ]]
}

@test "default_boot_entry: the entry bootctl marks as default, after nested objects, arrays and strings" {
    cp "$FIXTURES/container/bootctl-list-uki.json" "$FAKE/bootctl-list.json"
    [ "$(default_boot_entry "$ESP")" = arch-linux.efi ]
    cat > "$FAKE/bootctl-list.json" <<'EOF'
[{"type":"type2","id":"a.efi","addons":[{"localAddon":"a.efi.extra.d/x.addon.efi","options":"x"}],"initrd":["/x"],"title":"\"isDefault\":true }{","isDefault":false},{"type":"type1","id":"b.conf","isDefault":true}]
EOF
    [ "$(default_boot_entry "$ESP")" = b.conf ]
    echo '[]' > "$FAKE/bootctl-list.json"
    run default_boot_entry "$ESP"
    [ "$status" -eq 1 ]
}

@test "cmd_rebuild: fails when the build has to wait" {
    rm "$FAKE/esp-mounted"
    run cmd_rebuild
    [ "$status" -eq 1 ]
}

@test "cmd_rebuild: fails when only the firmware entry fails, the image is installed" {
    rm "$FAKE/nvram"
    run cmd_rebuild
    [ "$status" -eq 1 ]
    [[ $output == *"installed $ESP/$ESP_IMAGE"* ]]
    [[ $output == *"adding the firmware boot entry \"$LABEL\" failed: the next package install or update tries again" ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -f "$ESP/$ESP_ADDON" ]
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

@test "hook-update: a new addon and the retried firmware entry in one run" {
    fake_installed
    touch "$STATE_DIR/firmware-pending"
    sed -i 's/^KEYMAP=.*/KEYMAP=de-latin1/' "$VCONSOLE_CONF"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"new kernel command line of the recovery"* ]]
    [[ $output == *"added the firmware boot entry \"$LABEL\""* ]]
    [[ $(cat "$ESP/$ESP_ADDON") == *"vconsole.keymap=de-latin1" ]]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    [ ! -e "$STATE_DIR/firmware-pending" ]
}

@test "hook-update: the retry waits in a container, a booted snapshot, without UEFI or ESP" {
    fake_installed
    touch "$STATE_DIR/firmware-pending"
    echo systemd-nspawn > "$FAKE/container"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    echo none > "$FAKE/container"
    echo overlay > "$FAKE/root-fstype"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    echo btrfs > "$FAKE/root-fstype"
    rm "$FAKE/esp-mounted"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    touch "$FAKE/esp-mounted"
    rm -r "$SYS_EFI"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    run ! called '^efibootmgr'
    [ -f "$STATE_DIR/firmware-pending" ]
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

@test "hook-update: a new keymap gives a new addon without a build" {
    fake_installed
    sed -i 's/^KEYMAP=.*/KEYMAP=de-latin1/' "$VCONSOLE_CONF"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"new kernel command line of the recovery"* ]]
    [[ $(cat "$ESP/$ESP_ADDON") == *"vconsole.keymap=de-latin1" ]]
    [[ $(cat "$STATE_DIR/cmdline") == *"vconsole.keymap=de-latin1" ]]
    run ! called '^mkinitcpio '
    [ "$(cat "$ESP/$ESP_IMAGE")" = "old image" ]
}

@test "hook-update: an image missing from the ESP is installed again with its addon and firmware entry" {
    fake_installed
    rm -r "$ESP/EFI"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [[ $output == *"rebuild: $ESP/$ESP_IMAGE is missing"* ]]
    [ "$(cat "$ESP/$ESP_IMAGE")" = "image with kernel 7.3.6-arch1-1" ]
    [ -f "$ESP/$ESP_ADDON" ]
    [ -n "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 "$(fw_loader)" < "$FAKE/nvram")" ]
}

@test "hook-update: a missing addon is installed again" {
    fake_installed
    rm "$ESP/$ESP_ADDON"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    [ -f "$ESP/$ESP_ADDON" ]
}

@test "hook-update: in a booted snapshot, with its empty state directory, no reason and no build" {
    echo overlay > "$FAKE/root-fstype"
    run cmd_hook_update <<< fzf
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: the root is an overlay (booted snapshot), the recovery stays as it is" ]
    no_build
    [ ! -e "$STATE_DIR/pending" ]
}

@test "hook-update: no addon update in a container or a booted snapshot" {
    fake_installed
    sed -i 's/^KEYMAP=.*/KEYMAP=de-latin1/' "$VCONSOLE_CONF"
    echo systemd-nspawn > "$FAKE/container"
    run cmd_hook_update <<< tree
    echo none > "$FAKE/container"
    echo overlay > "$FAKE/root-fstype"
    run cmd_hook_update <<< tree
    [ "$status" -eq 0 ]
    run ! called '^ukify '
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

@test "hook-remove: image, addons, firmware entry and state are gone" {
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

@test "hook-remove: nothing in a booted snapshot" {
    fake_installed
    ensure_firmware_entry "$ESP"
    cp "$FAKE/nvram" "$FAKE/nvram.before"
    echo overlay > "$FAKE/root-fstype"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [ -f "$ESP/$ESP_IMAGE" ]
    [ -f "$ESP/$ESP_ADDON" ]
    [ -d "$STATE_DIR" ]
    cmp "$FAKE/nvram" "$FAKE/nvram.before"
}

@test "hook-remove: says what is left when no ESP is mounted, the firmware entry too" {
    fake_installed
    rm "$FAKE/esp-mounted"
    run cmd_hook_remove
    [ "$status" -eq 0 ]
    [[ $output == *"no ESP is mounted: remove $ESP_IMAGE and its .extra.d directory from it by hand"* ]]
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

@test "main: help and the usage for an unknown command" {
    run main help
    [ "$status" -eq 0 ]
    [[ $output == "Usage: arch-recovery <command>"* ]]
    run main frobnicate
    [ "$status" -eq 2 ]
    [[ $output == "Usage: arch-recovery <command>"* ]]
}

@test "main: the hook commands" {
    require_root() { :; }
    run main hook-update <<< tree
    [ "$status" -eq 0 ]
    [ -f "$ESP/$ESP_IMAGE" ]
    run main hook-remove
    [ "$status" -eq 0 ]
    [ ! -e "$ESP/$ESP_IMAGE" ]
}
