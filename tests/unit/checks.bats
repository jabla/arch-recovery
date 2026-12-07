#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
    fake_uki_boot
    # The recovery on the ESP: the default entry check needs it
    mkdir -p "$ESP/${ESP_IMAGE%/*}"
    echo image > "$ESP/$ESP_IMAGE"
}

# The preview of the fixture $1 (base/name without .json) as bootctl's list
preview() {
    cp "$FIXTURES/$1.json" "$FAKE/bootctl-list.json"
}

@test "check_boot: booted with UEFI" {
    run check_boot
    [ "$output" = "arch-recovery: ok: booted with UEFI" ]
    rm -r "$SYS_EFI"
    run ! check_boot
    [ "$output" = "arch-recovery: failed: not booted with UEFI" ]
}

@test "check_esp: the ESP at its place, no XBOOTLDR partition on its disk" {
    run check_esp
    [ "$output" = "arch-recovery: ok: the ESP is mounted at $ESP" ]
    echo "vda3 $XBOOTLDR_TYPE" >> "$FAKE/parttypes"
    run ! check_esp
    [ "$output" = "arch-recovery: failed: the disk /dev/vda has an XBOOTLDR partition: arch-recovery needs the ESP at $ESP and no XBOOTLDR partition, see $README_REQUIREMENTS" ]
    rm "$FAKE/parttypes"
    run ! check_esp
    [ "${lines[-1]}" = "arch-recovery: failed: the partitions of the ESP's disk cannot be read" ]
}

@test "check_esp: no ESP mounted, an ESP somewhere else" {
    # shellcheck disable=SC2034 # read by the library
    ESP_MOUNT=/boot
    run ! check_esp
    [ "$output" = "arch-recovery: failed: the ESP is mounted at $ESP: arch-recovery needs the ESP at /boot and no XBOOTLDR partition, see $README_REQUIREMENTS" ]
    rm "$FAKE/esp-mounted"
    run ! check_esp
    [ "$output" = "arch-recovery: failed: no ESP is mounted: arch-recovery needs the ESP at /boot and no XBOOTLDR partition, see $README_REQUIREMENTS" ]
}

@test "check_esp: /etc/fstab without a vfat line for /boot fails" {
    local want="arch-recovery: failed: $FSTAB mounts no ESP (vfat) at $ESP: a rollback mounts the ESP with this line, see $README_REQUIREMENTS"
    sed -i 's|\(/boot[[:space:]]*\)vfat|\1ext4|' "$FSTAB"
    grep -qE '[[:space:]]/boot[[:space:]]+ext4' "$FSTAB"
    run ! check_esp
    [ "$output" = "$want" ]
    sed -i '/[[:space:]]\/boot[[:space:]]/d' "$FSTAB"
    run ! check_esp
    [ "$output" = "$want" ]
}

@test "check_sdboot: systemd-boot 260 or newer on the ESP" {
    run check_sdboot
    [ "$output" = "arch-recovery: ok: systemd-boot 262.2-1-arch is on the ESP" ]
    fake_sdboot 260-1-arch
    run check_sdboot
    [ "$output" = "arch-recovery: ok: systemd-boot 260-1-arch is on the ESP" ]
}

@test "check_sdboot: an older systemd-boot names bootctl update" {
    fake_sdboot 257.9-1-arch
    run ! check_sdboot
    [ "$output" = "arch-recovery: failed: systemd-boot 257.9-1-arch on the ESP is older than 260: run sudo bootctl update" ]
}

@test "check_sdboot: a boot loader file without a version, no systemd-boot, no ESP" {
    fake_sdboot
    run ! check_sdboot
    [ "$output" = "arch-recovery: failed: $ESP/EFI/systemd/systemd-bootx64.efi has no version of systemd-boot: arch-recovery needs systemd-boot 260 or newer" ]
    rm -r "$ESP/EFI/systemd"
    run ! check_sdboot
    [ "$output" = "arch-recovery: failed: systemd-boot is not installed on the ESP: arch-recovery needs it as the boot loader" ]
    fake_sdboot 262.2-1-arch
    rm "$FAKE/esp-mounted"
    run ! check_sdboot
    [[ $output == *"systemd-boot is not installed on the ESP"* ]]
}

@test "check_root: / in a Btrfs subvolume below the top level" {
    run check_root
    [ "$output" = "arch-recovery: ok: / is the Btrfs subvolume /@" ]
    sed -i 's|FSROOT="/@"|FSROOT="/"|' "$FAKE/findmnt-root"
    run ! check_root
    [ "$output" = "arch-recovery: failed: / is the top level of its Btrfs file system: arch-recovery needs / in a subvolume, see $README_REQUIREMENTS" ]
    sed -i 's|FSTYPE="btrfs"|FSTYPE="ext4"|' "$FAKE/findmnt-root"
    run ! check_root
    [ "$output" = "arch-recovery: failed: / is not on Btrfs: arch-recovery needs / in a Btrfs subvolume, see $README_REQUIREMENTS" ]
}

@test "check_home: /home on another file system or subvolume than /" {
    run check_home
    [ "$output" = "arch-recovery: ok: /home is not part of the root subvolume" ]
    # A directory of the root subvolume, also when bind mounted onto /home
    fake_in_root /home
    run ! check_home
    [ "$output" = "arch-recovery: failed: /home is part of the root subvolume: arch-recovery needs /home in its own subvolume or file system, see $README_REQUIREMENTS" ]
    sed -i '\|^/home |d' "$FAKE/stat-devices"
    run ! check_home
}

@test "check_snapper: the config root keeps its snapshots in the nested subvolume /.snapshots" {
    run check_snapper
    [ "$output" = "arch-recovery: ok: Snapper's config root keeps its snapshots in /.snapshots" ]
    called '^snapper --no-dbus --jsonout list-configs$'
}

@test "check_snapper: Snapper missing or without the config root names the commands" {
    local create='sudo snapper -c root create-config / and sudo systemctl enable --now snapper-timeline.timer snapper-cleanup.timer'
    echo '{"configs": [{"config": "home", "subvolume": "/home"}]}' > "$FAKE/snapper-configs"
    run ! check_snapper
    [ "$output" = "arch-recovery: failed: Snapper has no config root for /: run $create" ]
    rm "$FAKE/snapper-configs"
    run ! check_snapper
    [ "$output" = "arch-recovery: failed: Snapper is not installed: install snapper, then run $create" ]
}

@test "check_snapper: /.snapshots as its own mount or as a directory" {
    local need='arch-recovery needs the subvolume that snapper -c root create-config / makes'
    cp "$FIXTURES/ai45-snapper/findmnt-snapshots-own-mount-P.txt" "$FAKE/mountpoints/.snapshots"
    run ! check_snapper
    [ "$output" = "arch-recovery: failed: /.snapshots is its own mount of /@.snapshots, which is not supported: $need" ]
    rm "$FAKE/mountpoints/.snapshots"
    echo '/.snapshots inode 257 directory' >> "$FAKE/stat-inodes"
    run ! check_snapper
    [ "$output" = "arch-recovery: failed: /.snapshots is not a Btrfs subvolume: $need" ]
}

@test "check_default: the system's UKI stays the default" {
    run check_default
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: ok: systemd-boot does not start the recovery by default" ]
    called "^bootctl --esp-path=$ESP list --json=short --no-pager\$"
}

@test "check_default: the recovery before type #1 entries without default fails with a generic fix" {
    preview container/bootctl-preview-type1
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: systemd-boot would start the recovery by default: add a line \"default <ID>\" to $ESP/loader/loader.conf, with the ID of this system's entry from bootctl list" ]
}

@test "check_default: passes with a default in loader.conf or set by bootctl" {
    local case
    fake_loader_var LoaderEntryDefault arch-linux.efi
    for case in container/bootctl-preview-type1-default ai45-snapper/bootctl-preview-saved \
        ai45-snapper/bootctl-preview-default-var-linux; do
        preview "$case"
        run check_default
        [ "$status" -eq 0 ]
    done
}

@test "check_default: the recovery as the default by bootctl set-preferred or set-default names the command that unsets it" {
    local fail='arch-recovery: failed: systemd-boot would start the recovery by default: run sudo bootctl'
    preview ai45-snapper/bootctl-preview-default-var-recovery
    fake_loader_var LoaderEntryDefault arch-recovery.efi
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "$fail set-default ''" ]
    # Any value counts, a glob too
    fake_loader_var LoaderEntryPreferred 'arch-*'
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "$fail set-preferred '' and sudo bootctl set-default ''" ]
    rm "$SYS_EFI"/efivars/LoaderEntryDefault-*
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "$fail set-preferred ''" ]
}

@test "check_default: the recovery as the default without these EFI variables names the booted entry" {
    # The list after bootctl set-default arch-recovery.efi, here without the
    # variable: as with the line "default arch-recovery.efi" in loader.conf
    preview ai45-snapper/bootctl-preview-default-var-recovery
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: systemd-boot would start the recovery by default: use the line \"default arch-linux.efi\" in $ESP/loader/loader.conf" ]
}

@test "check_default: warnings of bootctl do not count" {
    preview ai45-snapper/bootctl-preview-loader-conf-garbage
    cp "$FIXTURES/ai45-snapper/bootctl-preview-loader-conf-garbage.stderr" "$FAKE/bootctl-list.stderr"
    run check_default
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: ok: systemd-boot does not start the recovery by default" ]
}

@test "check_default: fails when bootctl lists no recovery or bootctl fails" {
    preview ai45-snapper/bootctl-preview-not-uki
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: bootctl lists no recovery entry, so the default boot entry cannot be checked: run sudo arch-recovery rebuild" ]
    echo garbage > "$FAKE/bootctl-list.json"
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: the default boot entry cannot be checked: see sudo bootctl list" ]
    echo 'File system "/boot" is not a FAT EFI System Partition (ESP) file system.' > "$FAKE/bootctl-list.stderr"
    echo 1 > "$FAKE/bootctl-list.rc"
    run check_default
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: the default boot entry cannot be checked: see sudo bootctl list" ]
}

@test "check_kernel: the running kernel is installed" {
    run check_kernel
    [ "$output" = "arch-recovery: ok: the running kernel 7.3.6-arch1-1 is installed" ]
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    run ! check_kernel
    [ "$output" = "arch-recovery: failed: the running kernel 7.3.6-arch1-1 is not installed: reboot first, then run setup again" ]
}

@test "warn_snapshot_params: ok with a UKI made with /etc/kernel/cmdline" {
    run warn_snapshot_params
    [ "$output" = "arch-recovery: ok: a snapshot started from the recovery boots with the kernel parameters of the running system" ]
}

@test "warn_snapshot_params: a boot loader entry without /etc/kernel/cmdline names what the recovery's command line lacks" {
    local fix=': add them to /etc/kernel/cmdline, snapshots taken after that keep them'
    rm -r "$FAKE/root/etc/kernel"
    cp "$FIXTURES/ai45-type1/proc-cmdline.txt" "$PROC_CMDLINE"
    run warn_snapshot_params
    [ "$output" = "arch-recovery: warning: a snapshot started from the recovery boots without the kernel parameters zswap.enabled=0 rootfstype=btrfs$fix" ]
    mkdir "$FAKE/root/etc/kernel"
    echo 'zswap.enabled=0 rootfstype=btrfs' > "$FAKE/root/etc/kernel/cmdline"
    run warn_snapshot_params
    [[ $output == 'arch-recovery: ok: '* ]]
}

@test "warn_snapshot_params: the recovery's own parameters count, not those that the snapshot boot sets itself" {
    rm "$FAKE/root/etc/kernel/cmdline"
    echo 'initrd=\intel-ucode.img initrd=\initramfs-linux.img cryptdevice=UUID=1111:root rd.luks.name=1111=root root=/dev/mapper/root rootflags=subvol=@ rw ro resume=UUID=2222 resume_offset=1234 quiet vconsole.keymap=us splash' \
        > "$PROC_CMDLINE"
    run warn_snapshot_params
    [[ $output == 'arch-recovery: warning: a snapshot started from the recovery boots without the kernel parameters splash: '* ]]
}

@test "warn_snapshot_params: with /usr/lib/kernel/cmdline and /etc/cmdline.d the recovery's parameters do not count" {
    rm "$FAKE/root/etc/kernel/cmdline"
    mkdir -p "$FAKE/root/usr/lib/kernel" "$FAKE/root/etc/cmdline.d"
    echo 'zswap.enabled=0' > "$FAKE/root/usr/lib/kernel/cmdline"
    echo 'rootfstype=btrfs' > "$FAKE/root/etc/cmdline.d/btrfs.conf"
    printf '%s quiet\n' "$(cat "$FIXTURES/ai45-type1/proc-cmdline.txt")" > "$PROC_CMDLINE"
    run warn_snapshot_params
    [[ $output == 'arch-recovery: warning: a snapshot started from the recovery boots without the kernel parameters quiet: '* ]]
}

@test "warn_snapshot_params: the parameters of an addon to the system's UKI are missing" {
    cp "$FIXTURES/ai45-snapper/proc-cmdline.txt" "$PROC_CMDLINE"
    run warn_snapshot_params
    [[ $output == 'arch-recovery: warning: a snapshot started from the recovery boots without the kernel parameters console=uart,io,0x3f8 console=tty0: '* ]]
}

@test "run_checks all: one line per check" {
    run run_checks all
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'arch-recovery: %s\n' "ok: booted with UEFI" "ok: the ESP is mounted at $ESP" \
        "ok: systemd-boot 262.2-1-arch is on the ESP" "ok: / is the Btrfs subvolume /@" \
        "ok: /home is not part of the root subvolume" \
        "ok: Snapper's config root keeps its snapshots in /.snapshots" \
        "ok: systemd-boot does not start the recovery by default" \
        "ok: the running kernel 7.3.6-arch1-1 is installed" \
        "ok: a snapshot started from the recovery boots with the kernel parameters of the running system")" ]
}

@test "run_checks all: every failure at once, the default entry needs the ESP and systemd-boot" {
    fake_sdboot 257.9-1-arch
    sed -i 's|FSROOT="/@"|FSROOT="/"|' "$FAKE/findmnt-root"
    rm "$FAKE/snapper-configs"
    fake_in_root /home
    run run_checks all
    [ "$status" -eq 1 ]
    [ "$(grep -c ': failed: ' <<< "$output")" -eq 4 ]
    [[ $output == *"failed: systemd-boot 257.9-1-arch on the ESP is older than 260"* ]]
    [[ $output == *"failed: / is the top level of its Btrfs file system"* ]]
    [[ $output == *"failed: /home is part of the root subvolume"* ]]
    [[ $output == *"failed: Snapper is not installed"* ]]
    [[ $output == *"arch-recovery: skipped: the check of the default boot entry needs the ESP and systemd-boot 260 or newer"* ]]
    [[ $output == *"ok: the running kernel 7.3.6-arch1-1 is installed"* ]]
    run ! called '^bootctl .*list'
}

@test "run_checks: without the recovery on the ESP the default entry is skipped" {
    rm "$ESP/$ESP_IMAGE"
    run run_checks all
    [ "$status" -eq 0 ]
    [[ $output == *"arch-recovery: skipped: the default boot entry is checked with the recovery on the ESP"* ]]
    run ! called '^bootctl .*list'
}

@test "run_checks: without UEFI the other checks run" {
    rm -r "$SYS_EFI"
    sed -i 's|FSROOT="/@"|FSROOT="/"|' "$FAKE/findmnt-root"
    rm "$FAKE/snapper-configs"
    run run_checks all
    [ "$status" -eq 1 ]
    [ "$(grep -c ': failed: ' <<< "$output")" -eq 3 ]
    [ "${lines[0]}" = "arch-recovery: failed: not booted with UEFI" ]
    [[ $output == *"failed: / is the top level of its Btrfs file system"* ]]
    [[ $output == *"failed: Snapper is not installed"* ]]
    [[ $output == *"ok: systemd-boot does not start the recovery by default"* ]]
    [[ $output == *"ok: the running kernel 7.3.6-arch1-1 is installed"* ]]
    [[ $output != *"skipped: "* ]]
    run run_checks hook
    [ "$status" -eq 1 ]
    [ "$(grep -c ': failed: ' <<< "$output")" -eq 3 ]
}

@test "run_checks: a pending one-shot boot fails the default entry check, whatever entry it starts" {
    local pending="arch-recovery: failed: a one-shot boot is pending: reboot first or clear it with sudo bootctl set-oneshot ''"
    fake_oneshot arch-recovery.efi
    preview ai45-snapper/bootctl-preview-oneshot
    run run_checks all
    [ "$status" -eq 1 ]
    [[ $output == *"$pending"* ]]
    fake_oneshot arch-linux.efi
    preview ai45-snapper/bootctl-preview-oneshot-linux
    run run_checks all
    [ "$status" -eq 1 ]
    [[ $output == *"$pending"* ]]
    run ! called '^bootctl .*list'
}

@test "run_checks build: the hard checks, failures only" {
    cp "$FIXTURES/ai45-snapper/proc-cmdline.txt" "$PROC_CMDLINE"
    run run_checks build install
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    run run_checks build install
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: the running kernel 7.3.6-arch1-1 is not installed: reboot first, then run setup again" ]
}

@test "run_checks: before an install the default entry is skipped, a pending one-shot boot fails the commands" {
    local which
    preview ai45-snapper/bootctl-preview-default-var-recovery
    for which in all build hook; do
        run run_checks "$which" install
        [ "$status" -eq 0 ]
    done
    run run_checks all install
    [[ $output == *"arch-recovery: skipped: the default boot entry is checked with the recovery on the ESP"* ]]
    run ! called '^bootctl .*list'
    fake_oneshot arch-linux.efi
    for which in all build; do
        run run_checks "$which" install
        [ "$status" -eq 1 ]
        [[ $output == *"failed: a one-shot boot is pending: reboot first or clear it with sudo bootctl set-oneshot ''"* ]]
    done
    run run_checks hook install
    [ "$status" -eq 0 ]
}

@test "run_checks hook: no kernel check, no warnings, failures only" {
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    cp "$FIXTURES/ai45-snapper/proc-cmdline.txt" "$PROC_CMDLINE"
    run run_checks hook
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    called '^bootctl .*list'
    rm "$FAKE/snapper-configs"
    run run_checks hook
    [ "$status" -eq 1 ]
    [[ $output == "arch-recovery: failed: Snapper is not installed: "* ]]
}

@test "run_checks: the default entry fails every mode, it needs the ESP and systemd-boot" {
    local which
    preview ai45-snapper/bootctl-preview-default-var-recovery
    rm "$FAKE/snapper-configs"
    for which in all build hook; do
        run run_checks "$which"
        [ "$status" -eq 1 ]
        [[ $output == *"failed: Snapper is not installed: "* ]]
        [[ $output == *"failed: systemd-boot would start the recovery by default: "* ]]
    done
    # The default entry needs the ESP and systemd-boot
    fake_sdboot 257.9-1-arch
    : > "$CALLS"
    run run_checks hook
    [ "$status" -eq 1 ]
    run ! called '^bootctl .*list'
}

@test "run_checks hook: a pending one-shot boot skips the default entry" {
    fake_oneshot arch-recovery.efi
    preview ai45-snapper/bootctl-preview-oneshot
    run run_checks hook
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run ! called '^bootctl .*list'
}

@test "check_installed: the default entry of the recovery on the ESP, ok lines with all only" {
    run check_installed all
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: ok: systemd-boot does not start the recovery by default" ]
    run check_installed build
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    preview container/bootctl-preview-type1
    run check_installed hook
    [ "$status" -eq 1 ]
    [[ $output == "arch-recovery: failed: systemd-boot would start the recovery by default: "* ]]
}

@test "check_installed: nothing without the image, a pending one-shot boot fails the commands only" {
    preview container/bootctl-preview-type1
    rm "$ESP/$ESP_IMAGE"
    run check_installed all
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    echo image > "$ESP/$ESP_IMAGE"
    fake_oneshot arch-linux.efi
    run check_installed hook
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    run check_installed build
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: failed: a one-shot boot is pending: reboot first or clear it with sudo bootctl set-oneshot ''" ]
    run ! called '^bootctl .*list'
}
