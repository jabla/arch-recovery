# Booting a snapshot from the menu: the snapshot's own kernel with an
# initramfs from its own mkinitcpio plus our overlay hook, started by kexec.
# shellcheck shell=bash

# The subvolume of the root's Snapper snapshot number $1 for rootflags=:
# .snapshots is nested in the installed root's subvolume (archinstall).
# Fails for a path that a mount option cannot hold.
snapshot_subvol() {
    local fsroot path
    fsroot=$(findmnt -no FSROOT --mountpoint "$SYSROOT") && [[ -n $fsroot ]] || return 1
    path=${fsroot%/}/.snapshots/$1/snapshot
    [[ $path != *[,[:space:]]* ]] || return 1
    printf '%s\n' "$path"
}

# The kernel parameters of the system root $1 as its mkinitcpio puts them
# into a UKI: the first of /etc/kernel/cmdline and /usr/lib/kernel/cmdline,
# then /etc/cmdline.d/*.conf, without lines starting with #. Fails without
# these files. Read inside the root, where its links resolve.
uki_params() {
    local root=$1 f
    local -a files=()
    for f in etc/kernel/cmdline usr/lib/kernel/cmdline; do
        if root_run "$root" test -e "$f" && ! root_run "$root" test -d "$f"; then
            files+=("$f")
            break
        fi
    done
    if root_run "$root" test -d etc/cmdline.d; then
        mapfile -d '' -O "${#files[@]}" files < <(root_run "$root" \
            find etc/cmdline.d -xtype f -name '*.conf' -print0 | LC_ALL=C.UTF-8 sort -zVu)
    fi
    (( ${#files[@]} > 0 )) || return 1
    root_run "$root" grep -ha -- '^[^#]' "${files[@]}" | tr -s '\n' ' '
    echo
}

# The kernel parameters of the snapshot mounted at $1, those of its files.
# Without these files mkinitcpio takes the running command line, so this
# does too.
snapshot_params() {
    uki_params "$1" || cat "$PROC_CMDLINE"
}

# The command line to boot a snapshot with: the snapshot's parameters
# $1 without root=, rootflags=, rw, ro, resume= and resume_offset=. Then
# root= and, when $1 has none, the LUKS parameters of the recovery's command
# line $2. Then the subvolume $3 read-only and noresume: a snapshot must
# never resume a hibernated system.
snapshot_cmdline() {
    local param root='' luks=''
    local -a own recovery cmdline=() crypt=()
    read -ra own <<< "$1"
    read -ra recovery <<< "$2"
    for param in "${own[@]}"; do
        case $param in
            root=* | rootflags=* | rw | ro | resume=* | resume_offset=*) continue ;;
            cryptdevice=* | rd.luks=* | rd.luks.* | luks=* | luks.*) luks=1 ;;
        esac
        cmdline+=("$param")
    done
    for param in "${recovery[@]}"; do
        case $param in
            root=*) root=$param ;;
            cryptdevice=* | rd.luks=* | rd.luks.* | luks=* | luks.*) crypt+=("$param") ;;
        esac
    done
    [[ -n $root ]] || return 1
    cmdline+=("$root")
    [[ -n $luks ]] || cmdline+=("${crypt[@]}")
    cmdline+=("rootflags=subvol=$3" ro noresume)
    printf '%s\n' "${cmdline[*]}"
}

# The snapshot of Snapper's root config that the kernel command line $1
# boots, from the last subvol= of its last rootflags= as snapshot_cmdline
# sets it: the root subvolume as a path from the top level and the
# snapshot's number, tab-separated. Fails for any other command line. The
# notifier and the rollback of a booted snapshot both read it here.
cmdline_snapshot() {
    local param opt subvol=''
    local -a params opts
    read -ra params <<< "$1"
    for param in "${params[@]}"; do
        [[ $param == rootflags=* ]] || continue
        subvol=''
        IFS=, read -ra opts <<< "${param#rootflags=}"
        for opt in "${opts[@]}"; do
            [[ $opt != subvol=* ]] || subvol=${opt#subvol=}
        done
    done
    [[ $subvol =~ ^/*(.+)/\.snapshots/([0-9]+)/snapshot/*$ ]] || return 1
    printf '%s\t%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

# The fstab on stdin with the mount options $1 added to the ESP's (vfat at
# /boot, /efi or /boot/efi)
overlay_fstab() {
    awk -v opts="$1" '$1 !~ /^#/ && $3 == "vfat" && ($2 == "/boot" || $2 == "/efi" || $2 == "/boot/efi") {
        $4 = ($4 == "" ? "defaults" : $4) "," opts
    }
    { print }'
}

# The XDG autostart entry of the notifier in the booted snapshot
notifier_autostart() {
    cat <<EOF
[Desktop Entry]
Type=Application
Name=$LABEL
Comment=Offer to roll back to the booted snapshot
Exec=$OVERLAY_LIB/notifier
TryExec=$OVERLAY_LIB/notifier
NoDisplay=true
Terminal=false
EOF
}

# Write the files of the overlay over the snapshot at $1 into the directory
# $2: its fstab with the ESP read-only, systemd-remount-fs
# masked (the root is an overlay, not the Btrfs of the fstab), the random
# seed update masked (it writes to the ESP), the recovery's rollback with its
# lib files and the notifier with its autostart entry, beside the snapshot's
# own package.
overlay_upper() {
    local root=$1 upper=$2
    mkdir -p "$upper/etc/systemd/system" "$upper/etc/xdg/autostart" "$upper$OVERLAY_LIB/lib" ||
        return 1
    # ro=vfs leaves the file system writable, so a rollback from the snapshot
    # can mount it writable elsewhere. nofail: the booted snapshot does not
    # need the ESP.
    if root_run "$root" test -e etc/fstab; then
        root_run "$root" cat etc/fstab | overlay_fstab ro=vfs,nofail > "$upper/etc/fstab" || return 1
    fi
    ln -s /dev/null "$upper/etc/systemd/system/systemd-remount-fs.service" &&
        ln -s /dev/null "$upper/etc/systemd/system/systemd-boot-random-seed.service" &&
        notifier_autostart > "$upper/etc/xdg/autostart/$PKGNAME-notifier.desktop" &&
        cp "$PKGLIB"/lib/*.sh "$upper$OVERLAY_LIB/lib/" &&
        cp "$PKGLIB/rollback" "$PKGLIB/notifier" "$upper$OVERLAY_LIB/"
}

# Build the initramfs for the kernel version $2 of the snapshot mounted at
# $1 with the API file systems: its own mkinitcpio and configuration plus
# our overlay hook, into $1/run/arch-recovery/initramfs.img. The hook
# takes the overlay's files from its own directory. --nopost: the
# snapshot's post hooks are for its own images. An error in the system's
# configuration fails mkinitcpio but leaves an image, as for the system's
# own builds, so the image counts when it has the hook. Prints mkinitcpio's
# output.
build_initramfs() {
    local root=$1 kver=$2 hook=arch-recovery-overlay dir=/run/arch-recovery
    local -a opts=(--nopost -k "$kver" -g "$dir/initramfs.img" -A "$hook" -D "$dir/initcpio")
    mkdir -p "$root$dir/initcpio/install" "$root$dir/initcpio/hooks" &&
        cp "$PKGLIB/initcpio/install/$hook" "$root$dir/initcpio/install/" &&
        cp "$PKGLIB/initcpio/hooks/$hook" "$root$dir/initcpio/hooks/" &&
        overlay_upper "$root" "$root$dir/initcpio/arch-recovery/overlay" || return 1
    if root_run "$root" test -d etc/initcpio; then
        opts+=(-D /etc/initcpio)
    fi
    opts+=(-D /usr/lib/initcpio)
    root_run "$root" mkinitcpio "${opts[@]}"
    if [[ ! -s $root$dir/initramfs.img ]]; then
        err "mkinitcpio wrote no initramfs"
        return 1
    fi
    if ! root_run "$root" lsinitcpio "$dir/initramfs.img" | grep -qx "hooks/$hook"; then
        err "the initramfs lacks the overlay hook"
        return 1
    fi
}

# What to show of a failed build's output $1: mkinitcpio's ERROR lines with
# ours, else the end, which holds an error mkinitcpio names otherwise (an
# unknown option)
build_errors() {
    if grep -q ERROR <<< "$1"; then
        grep -E 'ERROR|^arch-recovery: ' <<< "$1"
    else
        tail -n 10 <<< "$1"
    fi
}

# The version of mkinitcpio in the system tree $1, from its pacman database.
# Fails when that lists no mkinitcpio.
mkinitcpio_version() {
    local dir
    for dir in "$1"/var/lib/pacman/local/mkinitcpio-[0-9]*/; do
        [[ -d $dir ]] || return 1
        dir=${dir%/}
        printf '%s\n' "${dir##*/mkinitcpio-}"
    done
}

# Unmount the snapshot mounted at $1 with its API file systems and remove
# the mount point. Prints the errors.
unmount_snapshot() {
    root_unmount_api "$1" && umount "$1" 2>&1 && rmdir "$1"
}

# Boot the root's Snapper snapshot number $1 with its kernel version $2: its
# own command line and, over the read-only snapshot, an overlay in RAM.
# Returns only when that failed. The recovery is still as before then.
# The overlay hook needs mkinitcpio 42 or newer: its busybox init mounts the
# root at /sysroot.
boot_snapshot() {
    local num=$1 kver=$2 subvol version root params cmdline out
    if ! subvol=$(snapshot_subvol "$num"); then
        show_message "Snapshot #$num cannot be booted" \
            "Its subvolume path is not usable in the kernel's rootflags=."
        return 1
    fi
    version=$(mkinitcpio_version "$(snapshot_dir "$num")")
    if [[ ! $version =~ ^([0-9]+) ]] || (( BASH_REMATCH[1] < 42 )); then
        show_message "Snapshot #$num cannot be booted" \
            "Booting it needs mkinitcpio 42 or newer. It has ${version:-none}."
        return 1
    fi
    msg "building an initramfs for snapshot #$num with its own mkinitcpio"
    if ! root=$(mkdir -p "$BOOT_DIR" && mktemp -d "$BOOT_DIR/snapshot.XXXXXX" 2>&1); then
        show_message "Snapshot #$num cannot be booted" "$root"
        return 1
    fi
    if ! out=$(mount --bind -o ro "$(snapshot_dir "$num")" "$root" 2>&1); then
        rmdir "$root"
        show_message "Snapshot #$num could not be mounted" "$out"
        return 1
    fi
    if ! out=$(root_mount_api "$root" 2>&1) || ! out=$(build_initramfs "$root" "$kver" 2>&1); then
        unmount_snapshot "$root" >/dev/null
        show_message "Snapshot #$num: initramfs build failed" "$(build_errors "$out")"
        return 1
    fi
    if ! params=$(snapshot_params "$root") ||
        ! cmdline=$(snapshot_cmdline "$params" "$(cat "$PROC_CMDLINE")" "$subvol"); then
        unmount_snapshot "$root" >/dev/null
        show_message "Snapshot #$num cannot be booted" \
            "Its kernel command line could not be made: the recovery's root= is missing."
        return 1
    fi
    msg "loading kernel $kver of snapshot #$num"
    if ! out=$(kexec -l "$root/usr/lib/modules/$kver/vmlinuz" \
        --initrd="$root/run/arch-recovery/initramfs.img" --command-line="$cmdline" 2>&1); then
        unmount_snapshot "$root" >/dev/null
        show_message 'The kernel could not be loaded' "Kernel $kver of snapshot #$num: $out"
        return 1
    fi
    unmount_snapshot "$root" >/dev/null
    msg "booting snapshot #$num"
    if ! out=$(systemctl kexec 2>&1); then
        kexec -u
        show_message 'The kexec reboot failed' "$out"
        return 1
    fi
    # The menu must not end (see run_menu)
    sleep infinity
}
