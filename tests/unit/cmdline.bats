#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
}

@test "recovery_cmdline: Btrfs root (ai45-snapper)" {
    fake_system ai45-snapper
    [ "$(recovery_cmdline)" = "quiet root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@ vconsole.keymap=us" ]
}

@test "recovery_cmdline: Btrfs root on LUKS (ai45-luks)" {
    fake_system ai45-luks
    [ "$(recovery_cmdline)" = "quiet root=UUID=d77043ba-65d8-4704-b66b-98dbf8731e00 rootflags=subvol=/@ cryptdevice=UUID=ea795cbd-2374-40b6-8c89-eff4a557f799:root rd.luks.name=ea795cbd-2374-40b6-8c89-eff4a557f799=root vconsole.keymap=us" ]
    called '^lsblk -nsP -o NAME,TYPE,FSTYPE,UUID /dev/mapper/root$'
}

@test "recovery_cmdline: no rootflags for a root that is not Btrfs" {
    fake_system
    echo 'SOURCE="/dev/vda2" UUID="5d0f5a3c-0f4e-4a35-9c58-7f6b2b0d9a11" FSTYPE="ext4" FSROOT="/"' > "$FAKE/findmnt-root"
    [ "$(recovery_cmdline)" = "quiet root=UUID=5d0f5a3c-0f4e-4a35-9c58-7f6b2b0d9a11 vconsole.keymap=us" ]
}

@test "recovery_cmdline: no keymap without vconsole.conf" {
    fake_system
    rm "$VCONSOLE_CONF"
    [ "$(recovery_cmdline)" = "quiet root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@" ]
}

@test "recovery_cmdline: the device when the root has no UUID" {
    fake_system
    echo 'SOURCE="/dev/vda2" UUID="" FSTYPE="btrfs" FSROOT="/@"' > "$FAKE/findmnt-root"
    [ "$(recovery_cmdline)" = "quiet root=/dev/vda2 rootflags=subvol=/@ vconsole.keymap=us" ]
}

@test "recovery_cmdline: fails without the root mount" {
    fake_system
    rm "$FAKE/findmnt-root"
    run ! recovery_cmdline
}

@test "luks_cmdline: LUKS below LVM below the root" {
    fake_system
    printf '%s\n' 'NAME="vg-root" TYPE="lvm" FSTYPE="btrfs" UUID="d77043ba-65d8-4704-b66b-98dbf8731e00"' \
        'NAME="cryptlvm" TYPE="crypt" FSTYPE="LVM2_member" UUID="Yq3Ldh-0000"' \
        'NAME="vda2" TYPE="part" FSTYPE="crypto_LUKS" UUID="ea795cbd-2374-40b6-8c89-eff4a557f799"' \
        'NAME="vda" TYPE="disk" FSTYPE="" UUID=""' > "$FAKE/lsblk-stack"
    [ "$(luks_cmdline /dev/mapper/vg-root)" = "cryptdevice=UUID=ea795cbd-2374-40b6-8c89-eff4a557f799:cryptlvm rd.luks.name=ea795cbd-2374-40b6-8c89-eff4a557f799=cryptlvm" ]
}

@test "luks_cmdline: nothing for a plain partition" {
    fake_system
    run ! luks_cmdline /dev/vda2
}

@test "cmdline_value: the last value of the parameter, not of a longer name" {
    local luks
    luks=$(cat "$FIXTURES/ai45-luks/recovery-cmdline.txt")
    [ "$(cmdline_value "$luks" root)" = UUID=d77043ba-65d8-4704-b66b-98dbf8731e00 ]
    [ "$(cmdline_value "$luks" rootflags)" = subvol=/@ ]
    [ "$(cmdline_value "$luks" rd.luks.name)" = ea795cbd-2374-40b6-8c89-eff4a557f799=root ]
    # A later value wins, as for the kernel
    [ "$(cmdline_value "root=/dev/sda2 quiet $luks" root)" = UUID=d77043ba-65d8-4704-b66b-98dbf8731e00 ]
}

@test "cmdline_value: fails without the parameter, an empty value is one" {
    run cmdline_value "$(cat "$FIXTURES/ai45-luks/recovery-cmdline.txt")" rootfstype
    [ "$status" -eq 1 ]
    run cmdline_value "quiet rootflags= ro" rootflags
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "root_device: UUID= as udev links it, a /dev path as it is, nothing else" {
    [ "$(root_device UUID=d77043ba-65d8-4704-b66b-98dbf8731e00)" = \
        /dev/disk/by-uuid/d77043ba-65d8-4704-b66b-98dbf8731e00 ]
    [ "$(root_device /dev/mapper/root)" = /dev/mapper/root ]
    run root_device LABEL=arch
    [ "$status" -eq 1 ]
    run root_device UUID=
    [ "$status" -eq 1 ]
}

@test "root_device: both forms of root= that recovery_cmdline writes" {
    fake_system
    [ "$(root_device "$(cmdline_value "$(recovery_cmdline)" root)")" = \
        /dev/disk/by-uuid/30e7e149-cea8-4c50-af97-71b88f62c801 ]
    echo 'SOURCE="/dev/vda2" UUID="" FSTYPE="btrfs" FSROOT="/@"' > "$FAKE/findmnt-root"
    [ "$(root_device "$(cmdline_value "$(recovery_cmdline)" root)")" = /dev/vda2 ]
}
