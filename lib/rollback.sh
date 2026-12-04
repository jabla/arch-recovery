# Rolling the installed root back to one of its Snapper snapshots, from the
# recovery's menu or from a booted snapshot. The root subvolume is replaced
# by a writable copy of the snapshot. Its nested subvolumes move along. The
# boot files on the ESP come from the snapshot's own kernels and presets.
# The old root stays as a read-only snapshot.
# shellcheck shell=bash

# The state of a rollback, set by rollback_begin and rollback_target:
#   RB_DEV   the Btrfs device
#   RB_WORK  the working directory (a tmpfs) with the top level of the file
#            system at RB_WORK/top
#   RB_LOCK  the lock's file descriptor
#   RB_ROOT  the root subvolume as a path from the top level (archinstall: @)
#   RB_NUM   the number of the snapshot to go back to

# True when $1 is the root directory of a Btrfs subvolume
is_subvolume() {
    [[ $(stat -c %i -- "$1" 2>/dev/null) == 256 &&
        $(stat -f -c %T -- "$1" 2>/dev/null) == btrfs ]]
}

# Lock out a second rollback, create the working directory and mount the
# top level of the Btrfs device $1 read-only there
rollback_begin() {
    RB_DEV=$1 RB_WORK=
    if ! exec {RB_LOCK}>"$RUN_DIR/$PKGNAME-rollback.lock" || ! flock -n "$RB_LOCK"; then
        err "another rollback is running"
        return 1
    fi
    RB_WORK=$(mktemp -d "$RUN_DIR/$PKGNAME-rollback.XXXXXX") &&
        mount -t tmpfs -o mode=0700 "$PKGNAME" "$RB_WORK" &&
        mkdir "$RB_WORK/top" &&
        mount -o ro,subvolid=5 "$RB_DEV" "$RB_WORK/top"
}

# Go back to the snapshot number $2 of the root subvolume $1 (a path from
# the top level). Fails when either is missing or the snapshot holds no
# kernel.
rollback_target() {
    local entry=$RB_WORK/top/$1/.snapshots/$2
    RB_ROOT=$1 RB_NUM=$2
    if [[ -z $1 ]] || ! is_subvolume "$RB_WORK/top/$1"; then
        err "the root is no Btrfs subvolume below the top level"
        return 1
    fi
    if [[ ! $2 =~ ^[0-9]+$ ]] || [[ ! -f $entry/info.xml ]] || ! is_subvolume "$entry/snapshot"; then
        err "snapshot #$2 was not found in $1/.snapshots"
        return 1
    fi
    if [[ -z $(tree_kernels "$entry/snapshot") ]]; then
        err "snapshot #$2 holds no kernel"
        return 1
    fi
}

# Unmount everything below the working directory, remove it and release
# the lock
rollback_end() {
    local out
    if [[ -n ${RB_WORK-} ]]; then
        if mountpoint -q -- "$RB_WORK" && ! out=$(umount -R -- "$RB_WORK" 2>&1); then
            err "file systems of the rollback stay mounted below $RB_WORK: $out"
        else
            rmdir -- "$RB_WORK" 2>/dev/null || :
        fi
        RB_WORK=
    fi
    if [[ -n ${RB_LOCK-} ]]; then
        exec {RB_LOCK}>&-
        RB_LOCK=
    fi
}

# The description of the old root as a snapshot
old_root_description() {
    printf 'before rollback to #%s\n' "$RB_NUM"
}

# True when the system tree $1 has a pacman database without this package:
# updates of the restored system would no longer reach the recovery on the
# ESP
lacks_package() {
    local dir
    [[ -d $1/var/lib/pacman/local ]] || return 1
    for dir in "$1/var/lib/pacman/local/$PKGNAME"-*/; do
        dir=${dir%/}
        [[ ! ${dir##*/} =~ ^$PKGNAME-[^-]+-[^-]+$ ]] || return 1
    done
}

# The text of the question: the snapshot's number and path in the
# first two lines (rollback_screen keeps them in view), its description and
# kernels, what becomes of the current root and whether the snapshot lacks
# this package
rollback_summary() {
    local entry=$RB_WORK/top/$RB_ROOT/.snapshots/$RB_NUM date kernels
    local -A info
    read_snapper_info "$entry/info.xml" info
    kernels=$(tree_kernel_list "$entry/snapshot")
    date=$(local_date "$(SYSROOT=$RB_WORK/top/$RB_ROOT target_tz)" "${info[date]-}")
    printf 'Snapshot: #%s, %s\nPath: %s\nDescription: %s\nKernels: %s\n\n' "$RB_NUM" "$date" \
        "$RB_ROOT/.snapshots/$RB_NUM/snapshot" "${info[description]-}" "$kernels"
    printf 'The current root is kept as the read-only snapshot "%s",' "$(old_root_description)"
    printf ' to roll back to if this rollback goes wrong.\n'
    if lacks_package "$entry/snapshot"; then
        printf '\nThe snapshot lacks the %s package. Install it again after the rollback,' "$PKGNAME"
        printf ' else updates no longer reach the recovery.\n'
    fi
}

# Read the line of the fstab $1 for the mount point $3 (default /boot) into
# the associative array named $2: SOURCE, FSTYPE and OPTIONS. True when it is
# an ESP (vfat).
fstab_esp() {
    local line
    local -n esp_=$2
    line=$(findmnt --fstab --tab-file "$1" -nP -o SOURCE,FSTYPE,OPTIONS \
        --mountpoint "${3:-/boot}" 2>/dev/null)
    read_pairs "$line" esp_
    [[ ${esp_[FSTYPE]-} == vfat ]]
}

# The mount points of the fstab $1 without a trailing slash, one per line.
# Swap has none.
fstab_targets() {
    local target
    while IFS= read -r target; do
        [[ $target == /* ]] || continue
        while [[ $target == ?*/ ]]; do
            target=${target%/}
        done
        printf '%s\n' "$target"
    done < <(findmnt --fstab --tab-file "$1" -nr -o TARGET 2>/dev/null)
}

# The ESP for the system tree $1 whose /etc/fstab has no line for /boot,
# into the associative array named $2 as fstab_esp reads it: the ESP that
# the machine booted from, else the one at /boot in the current root's
# fstab. The restored system then boots with what systemd mounts at /boot.
# Fails when that may not be the ESP or the restored system would lack a
# mount point of the current root's fstab.
fallback_esp() {
    local snap=$1/etc/fstab cur=$RB_WORK/top/$RB_ROOT/etc/fstab file name dir target uuid missing=
    local -n fallback_=$2
    local -A at have=()
    for file in "$snap" "$cur"; do
        name="the snapshot's"
        [[ $file != "$cur" ]] || name="the current root's"
        for dir in /efi /boot/efi; do
            if fstab_esp "$file" at "$dir"; then
                err "$name /etc/fstab mounts the ESP (vfat) at $dir:" \
                    "a rollback to a snapshot without a /boot line needs it at /boot"
                return 1
            fi
        done
    done
    if ! fstab_esp "$cur" at && [[ -n ${at[FSTYPE]-} ]]; then
        err "the current root's /etc/fstab mounts no ESP (vfat) at /boot:" \
            "a rollback to a snapshot without a /boot line needs it there"
        return 1
    fi
    if [[ -n $(find "$1/boot" -mindepth 1 -print -quit 2>/dev/null) ]]; then
        err "the snapshot's /boot directory is not empty: its ESP is elsewhere"
        return 1
    fi
    while IFS= read -r target; do
        have["$target"]=1
    done < <(fstab_targets "$snap")
    while IFS= read -r target; do
        [[ $target == /boot || -n ${have["$target"]-} ]] || missing+=${missing:+, }$target
    done < <(fstab_targets "$cur")
    if [[ -n $missing ]]; then
        err "the snapshot's /etc/fstab mounts nothing at $missing:" \
            "the restored system would start without what the current root mounts there"
        return 1
    fi
    if uuid=$(loader_partuuid); then
        fallback_=(["SOURCE"]=PARTUUID=$uuid)
        msg "the snapshot's /etc/fstab mounts nothing at /boot: using the ESP PARTUUID=$uuid" \
            "that the machine booted from"
    elif fstab_esp "$cur" fallback_; then
        msg "the snapshot's /etc/fstab mounts nothing at /boot: using the ESP ${fallback_[SOURCE]-}" \
            "of the current root's /etc/fstab"
    else
        err "the snapshot's /etc/fstab mounts no ESP (vfat) at /boot"
        return 1
    fi
}

# True when the disk of the ESP mounted at $1 has no XBOOTLDR partition,
# which systemd mounts at /boot in place of the ESP. Says why when it has
# one or its partitions cannot be read.
no_xbootldr() {
    local source disk types
    if ! source=$(findmnt -nvo SOURCE --mountpoint "$1") ||
        ! disk=$(lsblk -ndpo PKNAME -- "$source") || [[ -z $disk ]] ||
        ! types=$(lsblk -nro PARTTYPE -- "$disk"); then
        err "the partitions of the disk of the ESP cannot be read"
        return 1
    fi
    if grep -qixF bc13c2ff-59e6-4262-a352-b275fd6f7172 <<< "$types"; then
        err "the disk $disk has an XBOOTLDR partition, which systemd mounts at /boot:" \
            "a rollback to a snapshot without a /boot line needs the ESP there"
        return 1
    fi
}

# Mount the ESP at $RB_WORK/esp with the options of its fstab line and rw
# last: an ESP that the system mounts read-only can still be written. The
# ESP is the one at /boot in the /etc/fstab of the system tree $1. When that
# has no line for /boot, it is the one of fallback_esp on a disk without an
# XBOOTLDR partition. Fails when it cannot: the rollback would replace the
# root and keep the old boot files.
mount_esp() {
    local esp=$RB_WORK/esp fallback=
    local -A fs
    if ! fstab_esp "$1/etc/fstab" fs; then
        if [[ -n ${fs[FSTYPE]-} ]]; then
            err "the snapshot's /etc/fstab mounts no ESP (vfat) at /boot"
            return 1
        fi
        fallback_esp "$1" fs || return 1
        fallback=1
    fi
    if ! mkdir "$esp" || ! mount -t vfat -o "${fs[OPTIONS]:+${fs[OPTIONS]},}rw" "${fs[SOURCE]-}" "$esp"; then
        err "mounting the ESP ${fs[SOURCE]-} failed"
        return 1
    fi
    if [[ -n $fallback ]] && ! no_xbootldr "$esp"; then
        return 1
    fi
    if ! touch "$esp/.$PKGNAME-write-test" 2>/dev/null || ! rm -f "$esp/.$PKGNAME-write-test"; then
        err "the ESP ${fs[SOURCE]-} is not writable"
        return 1
    fi
}

# Kernel version of the initramfs image or UKI $2, a path in the system
# tree $1: the first module directory that the tree's lsinitcpio lists
image_kver() {
    local list line
    list=$(root_run "$1" lsinitcpio "$2" 2>/dev/null < /dev/null) || return 1
    while IFS= read -r line; do
        if [[ $line =~ ^usr/lib/modules/([^/]+)(/|$) ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
            return 0
        fi
    done <<< "$list"
    return 1
}

# The files below the /boot directory $1 without the recovery's image and
# addons, NUL-terminated and sorted, relative to $1. With the find tests
# $2... only the files that pass them. -iname folds case as in the C locale.
boot_dir_files() {
    local boot=$1
    shift
    LC_ALL=C find "$boot" -path "$boot/$ESP_IMAGE.extra.d" -prune -o -type f ! -path "$boot/$ESP_IMAGE" \
        "$@" -printf '%P\0' | LC_ALL=C sort -z
}

# The paths that the mkinitcpio preset $1 of the kernel package $2 names, one
# per line on file descriptor 3, as mkinitcpio's pacman hook reads them to
# remove the kernel (read_preset): for each of its PRESETS the image, the
# UKI and a kernel copy, each from ALL_ when the preset has none of its own.
# Without a UKI of its own also the deprecated efi_image, which mkinitcpio
# builds then. Without PRESETS the hook's defaults. As for mkinitcpio, $1
# in the preset is the kernel package.
# shellcheck disable=SC2329 # run by preset_files in a new bash
preset_paths() {
    local p
    if [[ -s $1 ]]; then
        # shellcheck source=/dev/null
        . "$1" "$2"
    fi
    if [[ ! -v PRESETS ]]; then
        printf '%s\n' "/boot/vmlinuz-$2" "/boot/initramfs-$2.img" "/boot/initramfs-$2-fallback.img" >&3
        return 0
    fi
    for p in "${PRESETS[@]}"; do
        [[ $p =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        local -n preset_image=${p}_image preset_uki=${p}_uki preset_efi=${p}_efi_image \
            preset_kver=${p}_kver
        if [[ -v preset_image ]]; then
            printf '%s\n' "$preset_image"
        elif [[ -v ALL_image ]]; then
            printf '%s\n' "$ALL_image"
        fi
        if [[ -v preset_uki ]]; then
            printf '%s\n' "$preset_uki"
        else
            if [[ -v preset_efi ]]; then
                printf '%s\n' "$preset_efi"
            fi
            if [[ -v ALL_uki ]]; then
                printf '%s\n' "$ALL_uki"
            fi
        fi
        if [[ -v preset_kver ]]; then
            printf '%s\n' "$preset_kver"
        elif [[ -v ALL_kver ]]; then
            printf '%s\n' "$ALL_kver"
        fi
    done >&3
}

# The paths that the mkinitcpio preset of the kernel package $2 in the
# system tree $1 names (preset_paths), one per line. The tree's own bash
# reads the preset inside the tree with a clean environment, as the tree's
# mkinitcpio does: its links, the files it sources and the commands it runs
# are those of the tree. When that bash cannot run (a broken system), the
# recovery's bash reads it.
preset_files() {
    local script rc
    script="$(declare -f preset_paths); preset_paths \"\$@\""
    root_run "$1" bash -c "$script" bash "/etc/mkinitcpio.d/$2.preset" "$2" 3>&1 > /dev/null < /dev/null
    rc=$?
    if (( rc >= 125 && rc <= 127 )); then
        env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/bin LANG=C.UTF-8 "$BASH" -c "$script" bash \
            "$1/etc/mkinitcpio.d/$2.preset" "$2" 3>&1 > /dev/null < /dev/null
    fi
}

# The files below /boot that the mkinitcpio presets of the kernels of the
# system tree $1 name, relative to /boot, one per line: what its pacman hook
# removes with each kernel
preset_boot_files() {
    local pkgbase file
    while IFS=$'\t' read -r _ pkgbase; do
        while IFS= read -r file; do
            while [[ $file == *//* ]]; do
                file=${file//\/\//\/}
            done
            [[ $file != /boot/?* ]] || printf '%s\n' "${file#/boot/}"
        done < <(preset_files "$1" "$pkgbase")
    done < <(tree_kernels "$1")
}

# The kernels, initramfs images and UKIs on the /boot of the system tree $1
# that a rollback from the system tree $2 to $1 keeps or removes, one per
# line: "keep" or "remove", the path relative to /boot and for an image its
# kernel version, tab-separated. Only the files that the mkinitcpio presets
# of $1 or $2 name are this system's. Such a file stays when it belongs
# to a kernel of $1: a vmlinuz named after one of its kernel packages or
# equal to one of its kernels, an image of one of its kernel versions. It
# goes when it belongs to no kernel of $1 and the presets of $2 name it.
# Every other file is left out: those of other installations on the same
# ESP, the recovery's image and addons, files that lsinitcpio cannot read.
# A file to remove that is one to keep in another case stays. Names fold
# case as in the C locale. A Turkish locale would fold I to a dotless i.
boot_files() {
    local tree=$1 boot=$1/boot file name kver pkgbase keep line LC_ALL=C
    local -a lines=()
    local -A versions=() pkgbases=() ours=() current=() kept=()
    while IFS=$'\t' read -r kver pkgbase; do
        versions[$kver]=1
        pkgbases[$pkgbase]=1
    done < <(tree_kernels "$tree")
    # The ESP is FAT: names match in any case
    while IFS= read -r file; do
        ours["${file,,}"]=1
    done < <(preset_boot_files "$tree")
    while IFS= read -r file; do
        ours["${file,,}"]=1
        current["${file,,}"]=1
    done < <(preset_boot_files "$2")
    while IFS= read -r -d '' file; do
        [[ -n ${ours["${file,,}"]-} ]] || continue
        [[ -s $boot/$file ]] || continue
        name=${file##*/}
        keep=
        case $name in
            vmlinuz | vmlinuz-?*)
                [[ $name != vmlinuz-* || -z ${pkgbases[${name#vmlinuz-}]-} ]] || keep=1
                for kver in "${!versions[@]}"; do
                    ! cmp -s -- "$boot/$file" "$tree/usr/lib/modules/$kver/vmlinuz" || keep=1
                done
                kver=
                ;;
            *)
                kver=$(image_kver "$tree" "/boot/$file") || continue
                [[ -z ${versions[$kver]-} ]] || keep=1
                ;;
        esac
        if [[ -n $keep ]]; then
            kept["${file,,}"]=1
            lines+=("keep"$'\t'"$file"$'\t'"$kver")
        elif [[ -n ${current["${file,,}"]-} ]]; then
            lines+=("remove"$'\t'"$file"$'\t'"$kver")
        fi
    done < <(boot_dir_files "$boot" \( -name vmlinuz -o -name 'vmlinuz-?*' -o -name initramfs \
        -o -name 'initramfs-*.img' -o -iname '*.efi' \))
    for line in "${lines[@]}"; do
        IFS=$'\t' read -r _ file _ <<< "$line"
        if [[ $line == keep$'\t'* || -z ${kept["${file,,}"]-} ]]; then
            printf '%s\n' "$line"
        fi
    done
}

# The files below the /boot of the system tree $1 that differ from the copy
# of the ESP in $RB_WORK/orig or are new, relative to /boot. The recovery's
# image and addons are none of them, whatever the build did.
changed_boot_files() {
    local boot=$1/boot file
    while IFS= read -r -d '' file; do
        cmp -s -- "$boot/$file" "$RB_WORK/orig/$file" || printf '%s\n' "$file"
    done < <(boot_dir_files "$boot")
}

# True when the file $1 of boot_files is a PE file, which Secure Boot
# verifies and sbctl signs: a kernel or a UKI, no initramfs image
is_pe_boot_file() {
    local name=${1##*/} LC_ALL=C
    [[ $name == vmlinuz || $name == vmlinuz-?* || ${name,,} == *.efi ]]
}

# Install the kernels with the versions $2... in the system root $1 as its
# mkinitcpio pacman hook does after a kernel update: each kernel copied to
# its preset's path, the preset's images built
mkinitcpio_install() {
    local root=$1
    shift
    printf 'usr/lib/modules/%s/vmlinuz\n' "$@" |
        root_run "$root" /usr/share/libalpm/scripts/mkinitcpio install
}

# Mount the subvolume $1 (a path from the top level) read-only at
# $RB_WORK/$2 for the programs of its system, with the API file systems and
# its /var as an overlay in memory: sbctl updates its database when it signs
# a file listed there
mount_system() {
    local dir=$RB_WORK/$2
    mkdir "$dir" "$dir-var" "$dir-var-work" &&
        mount -o "ro,subvol=/$1" "$RB_DEV" "$dir" &&
        mount -t overlay overlay -o "lowerdir=$dir/var,upperdir=$dir-var,workdir=$dir-var-work" \
            "$dir/var" &&
        root_mount_api "$dir"
}

# The system whose sbctl signs the staged boot files: the snapshot's. When
# that does not want to sign (no keys) the current root's, mounted at
# $RB_WORK/cur with the staged /boot. Prints its root directory. Fails when
# neither wants to sign.
signing_root() {
    local cur=$RB_WORK/cur
    if signing_wanted "$RB_WORK/snap"; then
        printf '%s\n' "$RB_WORK/snap"
    elif mount_system "$RB_ROOT" cur && mount --bind "$RB_WORK/snap/boot" "$cur/boot" &&
        signing_wanted "$cur"; then
        printf '%s\n' "$cur"
    else
        return 1
    fi
}

# Build the snapshot's boot files without a change to the ESP: its
# kernels with its own presets and mkinitcpio, in a chroot of the snapshot
# whose /boot is an overlay over a copy of the ESP in memory, then its
# kernels and UKIs signed (signing_root). Afterwards $RB_WORK/install lists
# the new and changed files. $RB_WORK/remove lists the files to delete.
# $RB_WORK/old-root-keys exists when the current root's sbctl signed.
# Returns 2 when mkinitcpio reported errors but each kernel has an image, as
# after an update of the system that still boots. Its errors are shown last.
stage_boot_files() {
    local w=$RB_WORK snap=$RB_WORK/snap signer kver kind file built
    local -a kvers=()
    mount_system "$RB_ROOT/.snapshots/$RB_NUM/snapshot" snap && mount_esp "$snap" || return 1
    if ! mkdir "$w/orig" "$w/upper" "$w/ovl" || ! cp -a "$w/esp/." "$w/orig/"; then
        err "copying the ESP into memory failed"
        return 1
    fi
    mount -t overlay overlay -o "lowerdir=$w/orig,upperdir=$w/upper,workdir=$w/ovl" "$snap/boot" ||
        return 1
    while IFS=$'\t' read -r kver _; do
        kvers+=("$kver")
    done < <(tree_kernels "$snap")
    msg "building the boot files with the snapshot's mkinitcpio and presets"
    mkinitcpio_install "$snap" "${kvers[@]}" 2>&1 | tee -p "$w/build.log"
    built=${PIPESTATUS[0]}
    boot_files "$snap" "$w/top/$RB_ROOT" > "$w/files"
    for kver in "${kvers[@]}"; do
        if (( built != 0 )) &&
            ! awk -F '\t' -v k="$kver" '$1 == "keep" && $3 == k { n++ } END { exit !n }' "$w/files"; then
            err "building the boot files failed"
            return 1
        fi
    done
    signer=$(signing_root) || signer=
    if [[ $signer == "$w/cur" ]]; then
        : > "$w/old-root-keys"
    fi
    : > "$w/remove"
    while IFS=$'\t' read -r kind file _; do
        if [[ $kind == remove ]]; then
            msg "$file belongs to no kernel of the snapshot and goes from the ESP"
            printf '%s\n' "$file" >> "$w/remove"
        elif [[ -n $signer ]] && is_pe_boot_file "$file" &&
            ! sbctl_in "$signer" sign "/boot/$file" > /dev/null < /dev/null; then
            err "signing $file failed"
            return 1
        fi
    done < "$w/files"
    changed_boot_files "$snap" > "$w/install"
    if (( built != 0 )); then
        err "the snapshot's mkinitcpio reported errors, its boot files may be incomplete:"
        build_errors "$(< "$w/build.log")" >&2
        return 2
    fi
}

# Install the staged boot files on the ESP, each through a temporary copy,
# then delete the files of other kernels
install_boot_files() {
    local file
    while IFS= read -r file; do
        esp_copy "$RB_WORK/snap/boot/$file" "$RB_WORK/esp/$file" || return 1
    done < "$RB_WORK/install"
    while IFS= read -r file; do
        rm -f -- "$RB_WORK/esp/$file" || return 1
    done < "$RB_WORK/remove"
    sync -f "$RB_WORK/esp"
}

# Put the ESP's files back as they were before install_boot_files. The ESP
# is FAT: an installed file replaced the one of the copy in any case.
restore_boot_files() {
    local file orig rc=0 LC_ALL=C
    local -A origs=()
    while IFS= read -r -d '' file; do
        origs["${file,,}"]=$file
    done < <(boot_dir_files "$RB_WORK/orig")
    while IFS= read -r file; do
        orig=${origs["${file,,}"]-}
        if [[ -n $orig ]]; then
            esp_copy "$RB_WORK/orig/$orig" "$RB_WORK/esp/$file" || rc=1
        else
            rm -f -- "$RB_WORK/esp/$file" || rc=1
        fi
    done < "$RB_WORK/install"
    while IFS= read -r file; do
        esp_copy "$RB_WORK/orig/$file" "$RB_WORK/esp/$file" || rc=1
    done < "$RB_WORK/remove"
    sync -f "$RB_WORK/esp" || rc=1
    return "$rc"
}

# The paths of the subvolumes nested directly in the subvolume $1 (a path
# from the top level), relative to it, from the output of "btrfs subvolume
# list -o" on stdin. Fails on a path outside $1.
nested_paths() {
    local line path rc=0
    while IFS= read -r line; do
        [[ $line == *' path '* ]] || continue
        path=${line#* path }
        if [[ $path == "$1/"?* ]]; then
            printf '%s\n' "${path#"$1/"}"
        else
            rc=1
        fi
    done
    return "$rc"
}

# Create the missing parent directories of the path $3 below $2, with the
# mode and owner of the same directories below $1. Fails on a parent
# that is a symlink below $2: what is moved there would land where it
# points.
make_parents() {
    local from=$1 to=$2 rest=$3 dir=
    while [[ $rest == */* ]]; do
        dir+=${dir:+/}${rest%%/*}
        rest=${rest#*/}
        if [[ -L $to/$dir ]]; then
            err "$dir is a symlink in the new root"
            return 1
        fi
        [[ ! -e $to/$dir ]] || continue
        if ! mkdir -- "$to/$dir" || ! chown --reference="$from/$dir" -- "$to/$dir" ||
            ! chmod --reference="$from/$dir" -- "$to/$dir"; then
            err "creating $dir in the new root failed"
            return 1
        fi
    done
}

# Move the subvolumes nested in the subvolume $1 to the same paths in the
# subvolume $2 (paths from the top level), e.g. .snapshots, var/lib/machines
# and the recovery's own var/lib/arch-recovery. An empty directory in
# their place goes: a snapshot has one where the root had a nested
# subvolume. Anything else there stops the move. Btrfs moves no read-only
# subvolume to another directory: such one is writable while it moves.
move_nested() {
    local top=$RB_WORK/top list paths sub ro
    local -a subs=()
    if ! list=$(btrfs subvolume list -o "$top/$1") || ! paths=$(nested_paths "$1" <<< "$list"); then
        err "listing the subvolumes nested in $1 failed"
        return 1
    fi
    [[ -z $paths ]] || mapfile -t subs <<< "$paths"
    for sub in "${subs[@]}"; do
        make_parents "$top/$1" "$top/$2" "$sub" || return 1
        if [[ -L $top/$2/$sub ]] || { [[ -e $top/$2/$sub ]] && ! rmdir -- "$top/$2/$sub" 2>/dev/null; }; then
            err "$sub is in the way in $2"
            return 1
        fi
        ro=$(btrfs property get -ts "$top/$1/$sub" ro) || return 1
        if [[ $ro == ro=true ]] && ! btrfs property set -ts "$top/$1/$sub" ro false; then
            err "the read-only subvolume $sub cannot be made writable to move it"
            return 1
        fi
        if ! mv -T -- "$top/$1/$sub" "$top/$2/$sub"; then
            [[ $ro != ro=true ]] || btrfs property set -ts "$top/$1/$sub" ro true
            return 1
        fi
        if [[ $ro == ro=true ]] && ! btrfs property set -ts "$top/$2/$sub" ro true; then
            err "the nested subvolume $sub stays writable"
        fi
        msg "moved the nested subvolume $sub to $2"
    done
}

# The number after the highest numbered entry of Snapper's directory $1.
# Snapper itself keeps the directory of a deleted highest snapshot, so
# numbers are never used twice.
next_snapshot_number() {
    local entry max=0
    for entry in "$1"/*/; do
        entry=${entry%/}
        entry=${entry##*/}
        if [[ $entry =~ ^[0-9]+$ ]] && (( 10#$entry > max )); then
            max=$(( 10#$entry ))
        fi
    done
    printf '%s\n' "$(( max + 1 ))"
}

# Snapper's info.xml of a single snapshot with number cleanup: number $1,
# date $2 (UTC), description $3 (no XML markup characters)
snapper_info() {
    printf '<?xml version="1.0"?>\n<snapshot>\n  <type>single</type>\n  <num>%s</num>\n' "$1"
    printf '  <date>%s</date>\n  <description>%s</description>\n' "$2" "$3"
    printf '  <cleanup>number</cleanup>\n</snapshot>\n'
}

# Keep the old root, the subvolume $1 (a path from the top level), as a
# Snapper snapshot of the restored root, numbered after the highest one.
# Prints its number. A wrong rollback can be undone by a rollback to it.
# rollback_apply makes it read-only at its end: until then the undo can
# move it back.
keep_old_root() {
    local top=$RB_WORK/top dir num
    num=$(next_snapshot_number "$top/$RB_ROOT/.snapshots")
    dir=$top/$RB_ROOT/.snapshots/$num
    mkdir -- "$dir" || return 1
    if ! snapper_info "$num" "$(date -u '+%Y-%m-%d %H:%M:%S')" "$(old_root_description)" \
        > "$dir/info.xml" || ! mv -T -- "$top/$1" "$dir/snapshot"; then
        rm -f -- "$dir/info.xml"
        rmdir -- "$dir"
        return 1
    fi
    printf '%s\n' "$num"
}

# Undo rollback_apply's changes up to its step $1 (1: copy $2 of the
# snapshot made, 2: root renamed to $3, 3: copy renamed to the root, 4: old
# root moved to the snapshot number $4)
rollback_undo() {
    local step=$1 new=$2 old=$3 top=$RB_WORK/top dir=$RB_WORK/top/$RB_ROOT/.snapshots/${4-}
    if (( step >= 4 )); then
        if ! mv -T -- "$dir/snapshot" "$top/$old"; then
            err "undoing the rollback failed: $RB_ROOT is the copy of snapshot #$RB_NUM, the previous" \
                "root is snapshot #$4; roll back to it from the recovery's menu"
            return 1
        fi
        rm -f -- "$dir/info.xml"
        rmdir -- "$dir"
    fi
    if (( step >= 3 )) && { ! move_nested "$RB_ROOT" "$old" || ! mv -T -- "$top/$RB_ROOT" "$top/$new"; }; then
        err "undoing the rollback failed: $RB_ROOT is the copy of snapshot #$RB_NUM, the previous" \
            "root is $old; nested subvolumes may be in either"
        return 1
    fi
    if (( step >= 2 )) && ! mv -T -- "$top/$old" "$top/$RB_ROOT"; then
        err "undoing the rollback failed: the previous root is $old, there is no $RB_ROOT;" \
            "rename it back from a live system"
        return 1
    fi
    if ! btrfs -q subvolume delete "$top/$new"; then
        err "the copy $new of snapshot #$RB_NUM stays in the top level"
    fi
    err "the rollback was undone, the system is as before"
}

# The rollback's part before any change, after the question: build the
# boot files. Returns 1 when the rollback cannot go on, 2 when the user must
# decide (stage_boot_files).
rollback_stage() {
    local status
    msg "rolling back to snapshot #$RB_NUM, $RB_ROOT/.snapshots/$RB_NUM/snapshot"
    stage_boot_files
    status=$?
    if (( status != 0 && status != 2 )); then
        err "the rollback stopped, nothing was changed"
        return 1
    fi
    return "$status"
}

# Roll back (after rollback_stage): replace the root, move the nested
# subvolumes, keep the old root as a snapshot and install the boot
# files. A step that fails undoes the ones before it. Prints the log.
rollback_apply() {
    local top=$RB_WORK/top new old num step=3
    if ! mount -o remount,rw "$top" ||
        ! new=$(mktemp -u "$top/$RB_ROOT.new-XXXXXX") || ! old=$(mktemp -u "$top/$RB_ROOT.old-XXXXXX"); then
        err "the rollback stopped, nothing was changed"
        return 1
    fi
    new=${new#"$top/"} old=${old#"$top/"}
    msg "creating the new root from snapshot #$RB_NUM"
    if ! btrfs -q subvolume snapshot "$top/$RB_ROOT/.snapshots/$RB_NUM/snapshot" "$top/$new"; then
        err "the rollback stopped, nothing was changed"
        return 1
    fi
    if ! mv -T -- "$top/$RB_ROOT" "$top/$old"; then
        rollback_undo 1 "$new" "$old"
        return 1
    fi
    if ! mv -T -- "$top/$new" "$top/$RB_ROOT"; then
        rollback_undo 2 "$new" "$old"
        return 1
    fi
    if ! move_nested "$old" "$RB_ROOT"; then
        rollback_undo 3 "$new" "$old"
        return 1
    fi
    # The menu lists the old root from here on, also after an interruption
    if num=$(keep_old_root "$old"); then
        step=4
    fi
    # snap-pac's snapshots hold pacman's lock of their transaction
    rm -f -- "$top/$RB_ROOT/var/lib/pacman/db.lck"
    # On disk before the boot files are: those of a kernel whose modules
    # are only in the new root would not boot the old one
    if ! sync -f "$top"; then
        rollback_undo "$step" "$new" "$old" "$num"
        return 1
    fi
    msg "installing the boot files on the ESP"
    if ! install_boot_files; then
        restore_boot_files || err "restoring the ESP's files failed, they may not fit the root;" \
            "a rollback from the recovery builds them again"
        rollback_undo "$step" "$new" "$old" "$num"
        return 1
    fi
    if (( step == 4 )); then
        btrfs property set -ts "$top/$RB_ROOT/.snapshots/$num/snapshot" ro true ||
            err "snapshot #$num stays writable"
        msg "the previous root is snapshot #$num now ($(old_root_description))"
    else
        err "the previous root stays at $old in the top level of the file system"
    fi
    if [[ -e $RB_WORK/old-root-keys ]]; then
        err "the restored system has no sbctl keys of its own, the boot files are signed with" \
            "those of the previous root"
        err "until it has sbctl with these keys, Secure Boot refuses the boot files of its kernel updates"
    fi
    sync -f "$top"
    msg "rolled back to snapshot #$RB_NUM, reboot to start it"
}

# A screen of the menu with the line $1 and the choices $3...: the end of
# the file $2 in a pane below the line, with its first two lines (the
# snapshot's number and path) fixed at the top. Prints the chosen one.
rollback_screen() {
    local header=$1 file=$2
    shift 2
    # shellcheck disable=SC2016 # expanded by the shell of the preview
    printf '%s\n' "$@" | ROLLBACK_LOG=$file menu_fzf --header="$header" --disabled --prompt='' \
        --preview-window=down,65%,noinfo,follow,~2 \
        --preview='fold -s -w "$FZF_PREVIEW_COLUMNS" "$ROLLBACK_LOG"'
}

# Begin a rollback of the root mounted at $SYSROOT to its snapshot number
# $1 and print the question's text
rollback_menu_begin() {
    local line root
    local -A sys
    if ! line=$(findmnt -nvP -o SOURCE,FSTYPE,FSROOT --mountpoint "$SYSROOT"); then
        err "no root is mounted at $SYSROOT"
        return 1
    fi
    read_pairs "$line" sys
    if [[ ${sys[FSTYPE]-} != btrfs ]]; then
        err "the root at $SYSROOT is not on Btrfs"
        return 1
    fi
    root=${sys[FSROOT]-}
    rollback_begin "${sys[SOURCE]-}" && rollback_target "${root#/}" "$1" && rollback_summary
}

# Mount the restored root at $SYSROOT in place of the old one: the
# menu's picker and chroot then work on it
mount_restored_root() {
    umount -R "$SYSROOT" && mount -o "ro,subvol=/$RB_ROOT" "$RB_DEV" "$SYSROOT"
}

# Run the rollback step $1 with its output on the screen and added to the
# log file $2. Keyboard signals cannot stop it halfway.
rollback_step() {
    (trap '' INT QUIT TSTP HUP TERM PIPE; "$1") 2>&1 |
        (trap '' INT QUIT TSTP HUP TERM; exec tee -a "$2")
    return "${PIPESTATUS[0]}"
}

# Roll back to the root's Snapper snapshot number $1 from the menu: the
# question with the snapshot's details, the rollback with its log on the
# screen (and a second question when the snapshot's mkinitcpio reported
# errors), the log again with an offer to reboot. Afterwards $SYSROOT holds
# the restored root.
rollback_snapshot() {
    local log status choice
    if ! log=$(mktemp "$RUN_DIR/$PKGNAME-rollback-log.XXXXXX"); then
        show_message 'The rollback cannot start' "No log file in $RUN_DIR"
        return 1
    fi
    if ! rollback_menu_begin "$1" >> "$log" 2>&1; then
        rollback_end >> "$log" 2>&1
        rollback_screen 'The rollback cannot start' "$log" 'Back to the menu' > /dev/null
        rm -f "$log"
        return 1
    fi
    choice=$(rollback_screen "Roll back to snapshot #$1?" "$log" 'No, go back' 'Yes, roll back')
    if [[ $choice != 'Yes, roll back' ]]; then
        rollback_end
        rm -f "$log"
        return 0
    fi
    printf '\n' >> "$log"
    rollback_step rollback_stage "$log"
    status=$?
    if (( status == 2 )); then
        choice=$(rollback_screen 'The build reported errors. Roll back anyway?' "$log" \
            'No, go back' 'Yes, roll back')
        if [[ $choice != 'Yes, roll back' ]]; then
            rollback_end
            rm -f "$log"
            return 0
        fi
        status=0
    fi
    if (( status == 0 )); then
        rollback_step rollback_apply "$log"
        status=$?
    fi
    rollback_end >> "$log" 2>&1
    if (( status != 0 )); then
        rollback_screen 'The rollback failed' "$log" 'Back to the menu' > /dev/null
        rm -f "$log"
        return 1
    fi
    if ! mount_restored_root >> "$log" 2>&1; then
        err "the restored root could not be mounted at $SYSROOT, reboot before the next action" \
            >> "$log" 2>&1
    fi
    choice=$(rollback_screen 'Rollback done. Reboot now?' "$log" 'No, go back' 'Yes, reboot')
    rm -f "$log"
    if [[ $choice == 'Yes, reboot' ]]; then
        menu_reboot
    fi
}

# Block shutdown and reboot through logind (a desktop's Restart, the power
# key) with the reason $1 until unblock_shutdown: systemd-inhibit holds the
# lock while its command reads from RB_INHIBIT. Returns once the lock is
# held or could not be taken.
block_shutdown() {
    local line
    coproc RB_INHIBIT {
        exec systemd-inhibit --what=shutdown --mode=block --who="$LABEL" --why="$1" \
            sh -c 'echo; exec cat > /dev/null' 2> /dev/null
    }
    read -r line <&"${RB_INHIBIT[0]}" || :
}

unblock_shutdown() {
    local fd=${RB_INHIBIT[1]-} pid=${RB_INHIBIT_PID-}
    [[ -n $fd && -n $pid ]] || return 0
    exec {fd}>&-
    wait "$pid"
}

# Print the question $1 with [y/N]. True when the answer is y or yes.
answered_yes() {
    local answer LC_ALL=C
    printf '\n%s [y/N] ' "$1"
    read -r answer && [[ ${answer,,} =~ ^(y|yes)$ ]]
}

# Roll back to the booted snapshot, in a terminal of it, as root: the
# question, then the log, with a second question when the snapshot's
# mkinitcpio reported errors. The kernel command line $1 names the root
# device and the snapshot. A terminal that goes away before an answer is a
# "no". Once the rollback runs, neither signals nor a terminal that goes
# away stop it halfway. logind refuses shutdown and reboot while it
# changes the system. Returns 0 after a rollback or a "no", 1 when it
# failed, 2 when it cannot run here.
rollback_booted() {
    local dev pair root num status
    if (( EUID != 0 )); then
        err "this needs root"
        return 2
    fi
    if ! booted_snapshot; then
        err "this is no booted snapshot: roll back from the recovery's menu"
        return 2
    fi
    if ! dev=$(root_device "$(cmdline_value "$1" root)"); then
        err "the kernel command line names no root device"
        return 1
    fi
    if ! pair=$(cmdline_snapshot "$1"); then
        err "the booted system is no snapshot of Snapper's root config"
        return 1
    fi
    IFS=$'\t' read -r root num <<< "$pair"
    trap 'rollback_end; exit 130' INT QUIT TERM HUP PIPE
    if ! rollback_begin "$dev" || ! rollback_target "$root" "$num"; then
        rollback_end
        return 1
    fi
    rollback_summary
    if ! answered_yes "Roll back to snapshot #$num?"; then
        msg "nothing was changed"
        rollback_end
        return 0
    fi
    trap '' INT QUIT TSTP HUP TERM PIPE
    rollback_stage
    status=$?
    if (( status == 2 )); then
        trap 'rollback_end; exit 130' INT QUIT TERM HUP PIPE
        if ! answered_yes 'The build reported errors. Roll back anyway?'; then
            msg "nothing was changed"
            rollback_end
            return 0
        fi
        trap '' INT QUIT TSTP HUP TERM PIPE
        status=0
    fi
    if (( status == 0 )); then
        block_shutdown "Rolling back to snapshot #$num"
        rollback_apply
        status=$?
        unblock_shutdown
    fi
    rollback_end
    return "$status"
}
