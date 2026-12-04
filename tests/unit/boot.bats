#!/usr/bin/env bats

load helpers
load sysroot

# The recovery's command line on ai45-snappac-used, as its addon sets it
RECOVERY_CMDLINE='quiet root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@ vconsole.keymap=us'

setup() {
    setup_lib
    fake_root_run
    fake_sysroot
    fake_pkglib
    fake_snapshot_tree 5
    BOOT_DIR=$FAKE/run
    PROC_CMDLINE=$FAKE/proc-cmdline
    printf '%s\n' "$RECOVERY_CMDLINE" > "$PROC_CMDLINE"
    echo /@ > "$FAKE/fsroot"
    : > "$FAKE/mounts"
}

# The recovery's /usr/lib/arch-recovery: lib files, overlay hook, notifier
# and a stand-in for the rollback entry point
fake_pkglib() {
    PKGLIB=$FAKE/pkglib
    mkdir -p "$PKGLIB/lib" "$PKGLIB/initcpio/install" "$PKGLIB/initcpio/hooks"
    cp "$REPO"/lib/*.sh "$PKGLIB/lib/"
    cp "$REPO/initcpio/install/arch-recovery-overlay" "$PKGLIB/initcpio/install/"
    cp "$REPO/initcpio/hooks/arch-recovery-overlay" "$PKGLIB/initcpio/hooks/"
    cp "$REPO/image/usr/lib/arch-recovery/notifier" "$PKGLIB/"
    printf '#!/bin/bash\n' > "$PKGLIB/rollback"
}

# What booting snapshot $1 reads besides its kernel: the API mount points,
# /etc/kernel/cmdline and /etc/fstab of ai45-snappac-used
fake_snapshot_tree() {
    local dir
    dir=$(snapshot_dir "$1")
    mkdir -p "$dir"/{proc,sys,dev,run,tmp,etc/kernel}
    cp "$FIXTURES/ai45-snappac-used/etc-kernel-cmdline.txt" "$dir/etc/kernel/cmdline"
    cp "$FIXTURES/ai45-snappac-used/etc-fstab.txt" "$dir/etc/fstab"
}

# mount, umount and mountpoint on the mount table in $FAKE/mounts (one mount
# point per line). A bind mount copies the source tree to the mount point,
# its unmount empties it again. A mount whose arguments contain the text in
# $FAKE/mount-fails fails.
mount() {
    printf 'mount %s\n' "$*" >> "$CALLS"
    if [[ -s $FAKE/mount-fails && $* == *"$(cat "$FAKE/mount-fails")"* ]]; then
        echo "mount: ${!#}: permission denied." >&2
        return 32
    fi
    if [[ $1 == --bind ]]; then
        cp -a "${*: -2:1}/." "${!#}/"
    fi
    printf '%s\n' "${!#}" >> "$FAKE/mounts"
}

umount() {
    printf 'umount %s\n' "$*" >> "$CALLS"
    if ! grep -qxF -- "$1" "$FAKE/mounts"; then
        echo "umount: $1: not mounted." >&2
        return 32
    fi
    grep -vxF -- "$1" "$FAKE/mounts" > "$FAKE/mounts.new" || :
    mv "$FAKE/mounts.new" "$FAKE/mounts"
    if [[ $1 == "$BOOT_DIR"/snapshot.* ]]; then
        find "$1" -mindepth 1 -delete
    fi
}

mountpoint() {
    grep -qxF -- "${!#}" "$FAKE/mounts"
}

# The FSROOT of $SYSROOT from $FAKE/fsroot, other calls to the stub
findmnt() {
    if [[ $* == "-no FSROOT --mountpoint $SYSROOT" ]]; then
        printf 'findmnt %s\n' "$*" >> "$CALLS"
        cat "$FAKE/fsroot"
    else
        command findmnt "$@"
    fi
}

# root_run of the tests, defined after the library: the command runs in the
# root's directory, where chroot starts it, so relative paths are the same.
# mkinitcpio and lsinitcpio are fakes. mount --version prints
# $FAKE/mount-version (default util-linux 2.42.4).
# shellcheck disable=SC2329 # called by the library
fake_root_run() {
    root_run() {
        local root=$1
        shift
        case $1 in
            mkinitcpio) fake_mkinitcpio "$root" "${@:2}" ;;
            mount)
                [[ $2 == --version ]] || return 1
                cat "$FAKE/mount-version" 2>/dev/null ||
                    cat "$FIXTURES/container/mount-version-2.42.4.txt"
                ;;
            lsinitcpio)
                printf 'lsinitcpio %s\n' "${*:2}" >> "$CALLS"
                printf '%s\n' init usr/lib/modules/7.3.6-arch1-2/kernel/fs/overlayfs/overlay.ko.zst
                [[ -f $FAKE/image-without-hook ]] || echo hooks/arch-recovery-overlay
                ;;
            *) (cd "$root" && "$@") ;;
        esac
    }
}

# mkinitcpio: logs its arguments, prints the help in $FAKE/mkinitcpio-help
# (default 42.2's) and refuses --nopost when that help lacks it, as 39.2
# does. A build logs the hook directory it gets, writes an image to -g
# unless $FAKE/no-image exists, reports an error of the system's
# configuration when $FAKE/config-error exists.
fake_mkinitcpio() {
    local root=$1 image='' help=$FIXTURES/container/mkinitcpio-help-42.2.txt
    shift
    printf 'mkinitcpio %s\n' "$*" >> "$CALLS"
    [[ ! -f $FAKE/mkinitcpio-help ]] || help=$FAKE/mkinitcpio-help
    if [[ $1 == --help ]]; then
        cat "$help"
        return
    fi
    if [[ $* == *--nopost* ]] && ! grep -q -- --nopost "$help"; then
        cat "$FIXTURES/container/mkinitcpio-39.2-nopost.txt" >&2
        return 1
    fi
    (cd "$root/run/arch-recovery/initcpio" && find . | sort) > "$FAKE/hookdir"
    while (( $# )); do
        [[ $1 != -g ]] || image=$2
        shift
    done
    echo "==> Starting build: '7.3.6-arch1-2'"
    [[ -f $FAKE/no-image ]] || echo "initramfs" > "$root$image"
    if [[ -f $FAKE/config-error ]]; then
        echo "==> ERROR: module not found: 'nvidia'"
        echo "==> WARNING: errors were encountered during the build. The image may not be complete."
        return 1
    fi
}

# kexec -l needs the kernel and the initramfs when it runs. Fails when
# $FAKE/kexec-fails exists.
kexec() {
    printf 'kexec %s\n' "$*" >> "$CALLS"
    if [[ $1 == -l ]]; then
        [[ -f $2 && -s ${3#--initrd=} ]] || return 1
        if [[ -f $FAKE/kexec-fails ]]; then
            echo "kexec_file_load failed: Operation not permitted" >&2
            return 1
        fi
    fi
}

systemctl() {
    printf 'systemctl %s\n' "$*" >> "$CALLS"
    if [[ -f $FAKE/systemctl-fails ]]; then
        echo "Failed to start kexec.target: Unit kexec.target not found." >&2
        return 1
    fi
}

sleep() {
    printf 'sleep %s\n' "$*" >> "$CALLS"
}

@test "snapshot_subvol: below the installed root's subvolume, as rootflags= takes it" {
    [ "$(snapshot_subvol 5)" = /@/.snapshots/5/snapshot ]
    echo / > "$FAKE/fsroot"
    [ "$(snapshot_subvol 12)" = /.snapshots/12/snapshot ]
}

@test "snapshot_subvol: no path that breaks the mount options" {
    echo '/@root,2' > "$FAKE/fsroot"
    run snapshot_subvol 5
    [ "$status" -eq 1 ]
    echo '/@ root' > "$FAKE/fsroot"
    run snapshot_subvol 5
    [ "$status" -eq 1 ]
    : > "$FAKE/fsroot"
    run snapshot_subvol 5
    [ "$status" -eq 1 ]
}

@test "snapshot_params: /etc/kernel/cmdline, then /etc/cmdline.d in version order, no comments" {
    local dir
    dir=$(snapshot_dir 5)
    mkdir "$dir/etc/cmdline.d"
    printf '# zswap off\nzswap.max_pool_percent=5\n' > "$dir/etc/cmdline.d/10-zswap.conf"
    printf 'quiet\n\nsplash\n' > "$dir/etc/cmdline.d/2-quiet.conf"
    echo 'ignored' > "$dir/etc/cmdline.d/notes.txt"
    run snapshot_params "$dir"
    [ "$status" -eq 0 ]
    [ "$output" = "$(cat "$FIXTURES/ai45-snappac-used/etc-kernel-cmdline.txt") quiet splash zswap.max_pool_percent=5 " ]
}

@test "snapshot_params: /usr/lib/kernel/cmdline only without /etc/kernel/cmdline, not a directory" {
    local dir
    dir=$(snapshot_dir 5)
    mkdir -p "$dir/usr/lib/kernel"
    echo 'from usr/lib' > "$dir/usr/lib/kernel/cmdline"
    [ "$(snapshot_params "$dir")" = "$(cat "$FIXTURES/ai45-snappac-used/etc-kernel-cmdline.txt") " ]
    rm "$dir/etc/kernel/cmdline"
    mkdir "$dir/etc/kernel/cmdline"
    [ "$(snapshot_params "$dir")" = 'from usr/lib ' ]
}

@test "snapshot_params: without these files the running command line, as mkinitcpio does" {
    local dir
    dir=$(snapshot_dir 5)
    rm "$dir/etc/kernel/cmdline"
    [ "$(snapshot_params "$dir")" = "$RECOVERY_CMDLINE" ]
}

@test "snapshot_cmdline: the snapshot's parameters with the recovery's root, read-only" {
    run snapshot_cmdline "$(cat "$FIXTURES/ai45-snappac-used/etc-kernel-cmdline.txt")" \
        "$RECOVERY_CMDLINE" /@/.snapshots/5/snapshot
    [ "$status" -eq 0 ]
    [ "$output" = 'zswap.enabled=0 rootfstype=btrfs root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@/.snapshots/5/snapshot ro noresume' ]
}

@test "snapshot_cmdline: resume= and resume_offset= dropped, noresume added" {
    run snapshot_cmdline 'quiet resume=UUID=3333 resume_offset=1234 rw' "$RECOVERY_CMDLINE" /@/.snapshots/5/snapshot
    [ "$output" = 'quiet root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@/.snapshots/5/snapshot ro noresume' ]
}

@test "snapshot_cmdline: the snapshot's own LUKS parameters stay, the recovery's are not added" {
    local recovery
    fake_system ai45-luks
    recovery="quiet $(recovery_cmdline)"
    [[ $recovery == *' rd.luks.name='* ]]
    run snapshot_cmdline "$(cat "$FIXTURES/ai45-luks/etc-kernel-cmdline.txt")" "$recovery" \
        /@/.snapshots/2/snapshot
    [ "$output" = 'cryptdevice=PARTUUID=5b1630c3-f432-4ae3-ad4b-a71d2ce17896:root zswap.enabled=0 rootfstype=btrfs root=UUID=d77043ba-65d8-4704-b66b-98dbf8731e00 rootflags=subvol=/@/.snapshots/2/snapshot ro noresume' ]
}

@test "snapshot_cmdline: a snapshot without LUKS parameters gets the recovery's" {
    local recovery
    fake_system ai45-luks
    recovery="quiet $(recovery_cmdline)"
    run snapshot_cmdline 'zswap.enabled=0 rw' "$recovery" /@/.snapshots/2/snapshot
    [[ $output == 'zswap.enabled=0 root=UUID=d77043ba-65d8-4704-b66b-98dbf8731e00 cryptdevice=UUID='*':root rd.luks.name='*'=root rootflags=subvol=/@/.snapshots/2/snapshot ro noresume' ]]
}

@test "snapshot_cmdline: the recovery's last root=, none fails" {
    run snapshot_cmdline 'quiet' 'root=/dev/sda2 root=UUID=1111' /@/.snapshots/5/snapshot
    [ "$output" = 'quiet root=UUID=1111 rootflags=subvol=/@/.snapshots/5/snapshot ro noresume' ]
    run snapshot_cmdline 'quiet' 'quiet' /@/.snapshots/5/snapshot
    [ "$status" -eq 1 ]
}

@test "cmdline_snapshot: root subvolume and number of the booted snapshot from the last rootflags=" {
    [ "$(cmdline_snapshot "$(snapshot_cmdline quiet "$RECOVERY_CMDLINE" /@/.snapshots/17/snapshot)")" = @$'\t'17 ]
    [ "$(cmdline_snapshot 'rootflags=subvol=@ rootflags=compress=zstd,subvol=@/.snapshots/3/snapshot')" = @$'\t'3 ]
    [ "$(cmdline_snapshot 'rootflags=subvol=/sub/@/.snapshots/12/snapshot/')" = sub/@$'\t'12 ]
    run cmdline_snapshot "$RECOVERY_CMDLINE"
    [ "$status" -eq 1 ]
    run cmdline_snapshot 'rootflags=subvol=/@/.snapshots/3/snapshot rootflags=subvol=/@'
    [ "$status" -eq 1 ]
    # The kernel mounts with the last rootflags=, here the default subvolume
    run cmdline_snapshot 'rootflags=subvol=/@/.snapshots/3/snapshot rootflags=compress=zstd'
    [ "$status" -eq 1 ]
    run cmdline_snapshot 'quiet'
    [ "$status" -eq 1 ]
    # Snapshots of the top level and subvolume IDs are no snapshots snapshot_cmdline boots
    run cmdline_snapshot 'rootflags=subvol=/.snapshots/3/snapshot'
    [ "$status" -eq 1 ]
    run cmdline_snapshot 'rootflags=subvolid=268'
    [ "$status" -eq 1 ]
    run cmdline_snapshot 'rootflags=subvol=/@/.snapshots/x/snapshot'
    [ "$status" -eq 1 ]
}

@test "esp_options: ro=vfs from util-linux 2.41, else the ESP stays unmounted" {
    local root
    root=$(snapshot_dir 5)
    [ "$(esp_options "$root")" = ro=vfs,nofail ]
    cp "$FIXTURES/container/mount-version-2.40.4.txt" "$FAKE/mount-version"
    [ "$(esp_options "$root")" = noauto ]
    echo 'mount from util-linux 2.41 (libmount 2.41.0: btrfs)' > "$FAKE/mount-version"
    [ "$(esp_options "$root")" = ro=vfs,nofail ]
    echo 'mount from util-linux 3.0 (libmount 3.0: btrfs)' > "$FAKE/mount-version"
    [ "$(esp_options "$root")" = ro=vfs,nofail ]
    : > "$FAKE/mount-version"
    [ "$(esp_options "$root")" = noauto ]
}

@test "overlay_fstab: the ESP read-only for the mount, writable for a rollback" {
    overlay_fstab ro=vfs,nofail < "$FIXTURES/ai45-snappac-used/etc-fstab.txt" > "$FAKE/fstab"
    diff <(grep -v '/boot' "$FIXTURES/ai45-snappac-used/etc-fstab.txt") <(grep -v '/boot' "$FAKE/fstab")
    [ "$(grep '/boot' "$FAKE/fstab")" = 'UUID=FFB9-027A /boot vfat rw,relatime,fmask=0177,dmask=0077,codepage=437,iocharset=ascii,shortname=mixed,utf8,errors=remount-ro,ro=vfs,nofail 0 2' ]
}

@test "overlay_fstab: also at /efi and /boot/efi, with other file systems, comments and vfat mounts unchanged" {
    run overlay_fstab ro=vfs,nofail <<'EOF'
UUID=AAAA-BBBB /efi vfat umask=0077 0 2
UUID=CCCC-DDDD	/boot/efi	vfat	defaults	0	2
UUID=EEEE-FFFF /boot vfat
#UUID=1111-2222 /boot vfat defaults 0 2
UUID=3333-4444 /mnt/stick vfat defaults 0 2
UUID=5555 /boot ext4 defaults 0 2
EOF
    [ "$output" = "$(cat <<'EOF'
UUID=AAAA-BBBB /efi vfat umask=0077,ro=vfs,nofail 0 2
UUID=CCCC-DDDD /boot/efi vfat defaults,ro=vfs,nofail 0 2
UUID=EEEE-FFFF /boot vfat defaults,ro=vfs,nofail
#UUID=1111-2222 /boot vfat defaults 0 2
UUID=3333-4444 /mnt/stick vfat defaults 0 2
UUID=5555 /boot ext4 defaults 0 2
EOF
)" ]
}

@test "overlay_upper: fstab, masks, the rollback, lib files and the notifier with its autostart entry" {
    local upper=$FAKE/upper
    overlay_upper "$(snapshot_dir 5)" "$upper"
    cmp "$upper/etc/fstab" <(overlay_fstab ro=vfs,nofail < "$FIXTURES/ai45-snappac-used/etc-fstab.txt")
    [ "$(readlink "$upper/etc/systemd/system/systemd-remount-fs.service")" = /dev/null ]
    [ "$(readlink "$upper/etc/systemd/system/systemd-boot-random-seed.service")" = /dev/null ]
    grep -qx "Exec=$OVERLAY_LIB/notifier" "$upper/etc/xdg/autostart/arch-recovery-notifier.desktop"
    grep -qx 'Name=Arch Linux Recovery' "$upper/etc/xdg/autostart/arch-recovery-notifier.desktop"
    cmp "$upper$OVERLAY_LIB/rollback" "$PKGLIB/rollback"
    cmp "$upper$OVERLAY_LIB/notifier" "$PKGLIB/notifier"
    [ -x "$upper$OVERLAY_LIB/notifier" ]
    diff <(cd "$PKGLIB/lib" && ls) <(cd "$upper$OVERLAY_LIB/lib" && ls)
}

@test "overlay_upper: nothing over the snapshot's own arch-recovery files, in /usr only /usr/local" {
    local upper=$FAKE/upper
    overlay_upper "$(snapshot_dir 5)" "$upper"
    [ "$OVERLAY_LIB" = /usr/local/lib/arch-recovery ]
    [ "$(ls "$upper/usr")" = local ]
    # The notifier runs the rollback where the overlay puts it
    [[ $(rollback_script) == *" $OVERLAY_LIB/rollback"* ]]
}

@test "overlay_upper: with util-linux before 2.41 the ESP stays unmounted, a rollback can mount it" {
    cp "$FIXTURES/container/mount-version-2.40.4.txt" "$FAKE/mount-version"
    overlay_upper "$(snapshot_dir 5)" "$FAKE/upper"
    [ "$(grep '/boot' "$FAKE/upper/etc/fstab")" = 'UUID=FFB9-027A /boot vfat rw,relatime,fmask=0177,dmask=0077,codepage=437,iocharset=ascii,shortname=mixed,utf8,errors=remount-ro,noauto 0 2' ]
}

@test "overlay_upper: no fstab without one in the snapshot, no rollback without the entry point" {
    rm "$(snapshot_dir 5)/etc/fstab"
    overlay_upper "$(snapshot_dir 5)" "$FAKE/upper"
    [ ! -e "$FAKE/upper/etc/fstab" ]
    rm "$PKGLIB/rollback"
    run overlay_upper "$(snapshot_dir 5)" "$FAKE/upper2"
    [ "$status" -ne 0 ]
}

@test "build_initramfs: the snapshot's mkinitcpio with the overlay hook, its configuration" {
    local root
    root=$(snapshot_dir 5)
    run build_initramfs "$root" 7.3.6-arch1-2
    [ "$status" -eq 0 ]
    called '^mkinitcpio --nopost -k 7.3.6-arch1-2 -g /run/arch-recovery/initramfs.img -A arch-recovery-overlay -D /run/arch-recovery/initcpio -D /usr/lib/initcpio$'
    run ! called '^mkinitcpio .* -c '
    called '^lsinitcpio /run/arch-recovery/initramfs.img$'
    # The hook and the overlay's files were there for mkinitcpio
    grep -qx ./install/arch-recovery-overlay "$FAKE/hookdir"
    grep -qx ./hooks/arch-recovery-overlay "$FAKE/hookdir"
    grep -qx ./arch-recovery/overlay/etc/fstab "$FAKE/hookdir"
    cmp "$root/run/arch-recovery/initcpio/install/arch-recovery-overlay" \
        "$REPO/initcpio/install/arch-recovery-overlay"
}

@test "build_initramfs: a snapshot's mkinitcpio before 40 builds without --nopost" {
    cp "$FIXTURES/container/mkinitcpio-help-39.2.txt" "$FAKE/mkinitcpio-help"
    run build_initramfs "$(snapshot_dir 5)" 7.3.6-arch1-2
    [ "$status" -eq 0 ]
    called '^mkinitcpio -k 7.3.6-arch1-2 -g /run/arch-recovery/initramfs.img -A arch-recovery-overlay -D /run/arch-recovery/initcpio -D /usr/lib/initcpio$'
    run ! called '^mkinitcpio .*--nopost'
}

@test "build_initramfs: the system's /etc/initcpio before mkinitcpio's own hooks" {
    mkdir "$(snapshot_dir 5)/etc/initcpio"
    build_initramfs "$(snapshot_dir 5)" 7.3.6-arch1-2
    called ' -D /run/arch-recovery/initcpio -D /etc/initcpio -D /usr/lib/initcpio$'
}

@test "build_initramfs: an error of the system's configuration leaves an image with the hook" {
    touch "$FAKE/config-error"
    run build_initramfs "$(snapshot_dir 5)" 7.3.6-arch1-2
    [ "$status" -eq 0 ]
}

@test "build_initramfs: fails without an image" {
    touch "$FAKE/no-image"
    run build_initramfs "$(snapshot_dir 5)" 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    [[ $output == *'arch-recovery: mkinitcpio wrote no initramfs' ]]
}

@test "build_initramfs: fails without the hook in the image" {
    touch "$FAKE/image-without-hook"
    run build_initramfs "$(snapshot_dir 5)" 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    [[ $output == *'arch-recovery: the initramfs lacks the overlay hook' ]]
}

@test "build_errors: the error lines of mkinitcpio's output, else its end" {
    [ "$(build_errors "$(printf '%s\n' '==> Starting build' "==> ERROR: module not found: 'x'" '==> done')")" = \
        "==> ERROR: module not found: 'x'" ]
    [ "$(build_errors "$(seq 1 30)")" = "$(seq 21 30)" ]
}

@test "build_errors: mkinitcpio's own error without ERROR, not only ours" {
    local out
    out="$(cat "$FIXTURES/container/mkinitcpio-39.2-nopost.txt")"$'\n''arch-recovery: mkinitcpio wrote no initramfs'
    [ "$(build_errors "$out")" = "$out" ]
    # With ERROR lines: those and ours
    out=$(printf '%s\n' '==> Starting build' "==> ERROR: module not found: 'x'" \
        'arch-recovery: the initramfs lacks the overlay hook')
    [ "$(build_errors "$out")" = "$(sed 1d <<< "$out")" ]
}

@test "boot_snapshot: kexec of its kernel with its initramfs and command line" {
    local root
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 0 ]
    root=$(sed -n 's/^mount --bind -o ro .* //p' "$CALLS")
    [[ $root == "$BOOT_DIR"/snapshot.* ]]
    called "^mount --bind -o ro $SYSROOT/.snapshots/5/snapshot $root\$"
    called "^kexec -l $root/usr/lib/modules/7.3.6-arch1-2/vmlinuz --initrd=$root/run/arch-recovery/initramfs.img --command-line=zswap.enabled=0 rootfstype=btrfs root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@/.snapshots/5/snapshot ro noresume\$"
    # Everything unmounted before the reboot, the menu waits for it
    [ "$(grep -E '^(umount|systemctl|sleep)' "$CALLS")" = "$(printf '%s\n' "umount $root/tmp" \
        "umount $root/run" "umount $root/dev" "umount $root/sys" "umount $root/proc" "umount $root" \
        'systemctl kexec' 'sleep infinity')" ]
    [ ! -s "$FAKE/mounts" ]
    [ ! -e "$root" ]
    run ! called '^fzf'
}

@test "boot_snapshot: a failed build is shown, nothing stays mounted, no kexec" {
    local root
    touch "$FAKE/no-image"
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    called '^fzf .*--header=Snapshot #5: initramfs build failed'
    called "^fzf-text ==> Starting build: '7.3.6-arch1-2'$"
    called '^arch-recovery: mkinitcpio wrote no initramfs$'
    [ ! -s "$FAKE/mounts" ]
    root=$(sed -n 's/^mount --bind -o ro .* //p' "$CALLS")
    [ ! -e "$root" ]
    run ! called '^(kexec|systemctl)'
}

@test "boot_snapshot: a failed API mount is shown, nothing stays mounted" {
    echo devtmpfs > "$FAKE/mount-fails"
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    called '^fzf .*--header=Snapshot #5: initramfs build failed'
    called '^fzf-text mount: .*/dev: permission denied\.$'
    [ ! -s "$FAKE/mounts" ]
    run ! called '^mkinitcpio'
}

@test "boot_snapshot: a snapshot that cannot be mounted is shown" {
    printf '%s\n' --bind > "$FAKE/mount-fails"
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    called '^fzf .*--header=Snapshot #5 could not be mounted'
    [ -z "$(ls -A "$BOOT_DIR")" ]
}

@test "boot_snapshot: a kernel kexec cannot load is shown, nothing stays mounted" {
    touch "$FAKE/kexec-fails"
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    called '^fzf .*--header=The kernel could not be loaded'
    called '^fzf-text Kernel 7.3.6-arch1-2 of snapshot #5: kexec_file_load failed: Operation not permitted$'
    [ ! -s "$FAKE/mounts" ]
    run ! called '^systemctl'
}

@test "boot_snapshot: a failed kexec reboot unloads the kernel and is shown" {
    touch "$FAKE/systemctl-fails"
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    called '^kexec -u$'
    called '^fzf .*--header=The kexec reboot failed'
    called '^fzf-text Failed to start kexec.target: Unit kexec.target not found\.$'
    run ! called '^sleep'
}

@test "boot_snapshot: a subvolume path rootflags= cannot hold is shown before anything is mounted" {
    echo '/@a,b' > "$FAKE/fsroot"
    run boot_snapshot 5 7.3.6-arch1-2
    [ "$status" -eq 1 ]
    called '^fzf .*--header=Snapshot #5 cannot be booted'
    run ! called '^mount'
}
