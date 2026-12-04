#!/usr/bin/env bats
# shellcheck disable=SC2031 # run's subshells change the rollback's state only for themselves

load helpers
load sysroot

setup() {
    setup_lib
    RUN_DIR=$BATS_TEST_TMPDIR/run
    SYSROOT=$FAKE/sysroot
    mkdir -p "$RUN_DIR" "$SYSROOT"
    echo '{"installed":false,"setup_mode":false,"secure_boot":false}' > "$FAKE/tree-sbctl-status"
    printf '%s\n' 'SOURCE="/dev/vda2" FSTYPE="btrfs" FSROOT="/@"' > "$FAKE/sysroot-findmnt"
    echo /dev/vda1 > "$FAKE/esp-source"
    # The disk of archinstall: the ESP, the root
    printf '%s\n' '' c12a7328-f81f-11d2-ba4b-00a0c93ec93b 0fc63daf-8483-4772-8e79-3d69d8477de4 \
        > "$FAKE/parttypes"
    fake_library
    fake_disk
    fake_esp
}

# The library's checks of the fake disk and of the running system: a
# subvolume is a directory with a file .subvol, the system a booted snapshot
# when $FAKE/booted exists. root_run is the only way into fake_chroot.
fake_library() {
    # shellcheck disable=SC2329 # called by the library
    is_subvolume() { [[ -f $1/.subvol ]]; }
    # shellcheck disable=SC2329 # called by the library
    booted_snapshot() { [[ -f $FAKE/booted ]]; }
    # shellcheck disable=SC2329 # called by the library
    root_run() { fake_chroot "$@"; }
}

# A rollback that only records the traps it runs with and says "applied"
fake_apply() {
    # shellcheck disable=SC2329 # called by the library
    rollback_apply() {
        trap -p > "$FAKE/traps"
        echo applied
    }
}

# A system tree at $1, a subvolume, with the kernel $2 of the package $3
fake_tree() {
    local tree=$1
    mkdir -p "$tree"/{boot,dev,proc,run,sys,tmp,etc,var/lib/pacman/local}
    fake_tree_kernel "$@"
    cp "$FIXTURES/ai45-snappac-used/etc-fstab.txt" "$tree/etc/fstab"
    : > "$tree/.subvol"
}

# The kernel $2 of the package $3 in the system tree $1, with a preset that
# names the files fake_mkinitcpio_hook writes: archinstall's with
# default_image as well
fake_tree_kernel() {
    local tree=$1 kver=$2 pkgbase=$3
    mkdir -p "$tree/usr/lib/modules/$kver" "$tree/etc/mkinitcpio.d"
    printf '%s\n' "$pkgbase" > "$tree/usr/lib/modules/$kver/pkgbase"
    printf 'kernel %s\n' "$kver" > "$tree/usr/lib/modules/$kver/vmlinuz"
    printf '%s\n' "ALL_kver=\"/boot/vmlinuz-$pkgbase\"" "PRESETS=('default')" \
        "default_image=\"/boot/initramfs-$pkgbase.img\"" \
        "default_uki=\"/boot/EFI/Linux/arch-$pkgbase.efi\"" > "$tree/etc/mkinitcpio.d/$pkgbase.preset"
}

# The top level of ai45-snappac-used's file system at $FAKE/top: the root @
# with kernel 7.3.6-arch1-2, a linux-lts that the snapshots lack and its
# nested subvolumes (Snapper's .snapshots, systemd's var/lib/machines and
# var/lib/portables, the recovery's state), @home and Snapper's snapshots 4
# (snap-pac's pre snapshot, kernel 7.3.6-arch1-1, before the recovery was
# installed) and 5. A snapshot has an empty directory where the root has a
# nested subvolume.
fake_disk() {
    local top=$FAKE/top dir n
    fake_tree "$top/@" 7.3.6-arch1-2 linux
    fake_tree_kernel "$top/@" 6.12.60-1-lts linux-lts
    mkdir -p "$top/@/var/lib/pacman/local/arch-recovery-0.1.0-1" "$top/@home"
    : > "$top/@home/.subvol"
    for dir in .snapshots var/lib/machines var/lib/portables var/lib/arch-recovery; do
        mkdir -p "$top/@/$dir"
        : > "$top/@/$dir/.subvol"
    done
    echo "image" > "$top/@/var/lib/arch-recovery/arch-recovery.efi"
    fake_tree "$top/@/.snapshots/4/snapshot" 7.3.6-arch1-1 linux
    fake_tree "$top/@/.snapshots/5/snapshot" 7.3.6-arch1-2 linux
    for n in 4 5; do
        cp "$FIXTURES/ai45-snappac-used/snapper-root-$n-info.xml" "$top/@/.snapshots/$n/info.xml"
        mkdir -p "$top/@/.snapshots/$n/snapshot"/{.snapshots,var/lib/machines,var/lib/portables}
    done
    : > "$top/@/.snapshots/4/snapshot/var/lib/pacman/db.lck"
    mkdir -p "$top/@/.snapshots/5/snapshot"/{var/lib/arch-recovery,var/lib/pacman/local/arch-recovery-0.1.0-1}
}

# A read-only subvolume nested in the root at the path $1, as a received
# backup or a container image
fake_readonly() {
    mkdir -p "$FAKE/top/@/$1"
    : > "$FAKE/top/@/$1/.subvol"
    : > "$FAKE/top/@/$1/.ro"
}

# The ESP: systemd-boot, the root's UKI and kernel copy, a linux-lts that the
# snapshots lack, the recovery with its addon. Another installation's UKI,
# kernel and image of the root's kernel version, by names that no preset of
# the root or the snapshots has.
fake_esp() {
    mkdir -p "$ESP"/{EFI/BOOT,EFI/systemd,EFI/Linux/arch-recovery.efi.extra.d,loader}
    echo systemd-boot > "$ESP/EFI/BOOT/BOOTX64.EFI"
    echo systemd-boot > "$ESP/EFI/systemd/systemd-bootx64.efi"
    echo 'timeout 3' > "$ESP/loader/loader.conf"
    echo 'uki 7.3.6-arch1-2' > "$ESP/EFI/Linux/arch-linux.efi"
    echo 'kernel 7.3.6-arch1-2' > "$ESP/vmlinuz-linux"
    echo 'uki 6.12.60-1-lts' > "$ESP/EFI/Linux/arch-linux-lts.efi"
    echo 'kernel 6.12.60-1-lts' > "$ESP/vmlinuz-linux-lts"
    echo 'uki 7.3.5-arch1-1' > "$ESP/EFI/Linux/arch-recovery.efi"
    echo addon > "$ESP/EFI/Linux/arch-recovery.efi.extra.d/root.addon.efi"
    echo 'uki 7.3.6-arch1-2' > "$ESP/EFI/Linux/other-linux.efi"
    echo 'kernel 7.3.6-arch1-2' > "$ESP/vmlinuz-linux-zen"
    echo 'initramfs 7.3.6-arch1-2' > "$ESP/initramfs-linux-zen.img"
}

# The sums of the other installation's files on the ESP
foreign_sums() {
    (cd "$ESP" && md5sum EFI/Linux/other-linux.efi vmlinuz-linux-zen initramfs-linux-zen.img)
}

# Every path of the fake disk and the ESP with type and mode plus the
# checksums of the files: equal before and after means nothing changed
manifest() {
    (cd "$FAKE" && find top esp -printf '%y %m %p\n' | LC_ALL=C sort &&
        find top esp -type f -exec md5sum {} + | LC_ALL=C sort)
}

# A rollback to snapshot $1 of the fake disk, begun as the menu does
begin() {
    rollback_begin /dev/vda2 && rollback_target @ "$1"
}

# mount on the fake disk: the top level becomes a link to $FAKE/top, a
# subvolume a copy of it, the ESP and a bind mount a link to their source,
# an overlay a copy of its lower directory. $FAKE/mounts lists subvolumes as
# read-only, overlays as writable (see fake_writable).
mount() {
    local target=${*: -1} lower opt
    local -a opts
    printf 'mount %s\n' "$*" >> "$CALLS"
    case "$*" in
        "-t tmpfs -o mode=0700 $PKGNAME "*) ;;
        '-o ro,subvolid=5 '*) rmdir -- "$target" && ln -s "$FAKE/top" "$target" ;;
        '-o remount,rw '*) [[ ! -f $FAKE/remount-fails ]] ;;
        "-o ro,subvol=/"*" $SYSROOT") [[ ! -f $FAKE/sysroot-mount-fails ]] ;;
        '-o ro,subvol=/'*)
            cp -a -- "$FAKE/top/${2#ro,subvol=/}/." "$target/" && printf 'ro %s\n' "$target" >> "$FAKE/mounts"
            ;;
        '--bind '*) rm -rf -- "$target" && ln -s "$2" "$target" ;;
        '-t vfat '*)
            if [[ -f $FAKE/esp-mount-fails ]]; then
                echo "mount: $target: can't find UUID=FFB9-027A." >&2
                return 32
            fi
            # The last of ro and rw counts, as for mount(8)
            rm -f -- "$FAKE/esp-mounted-ro"
            IFS=, read -ra opts <<< "$4"
            for opt in "${opts[@]}"; do
                case $opt in
                    ro) : > "$FAKE/esp-mounted-ro" ;;
                    rw) rm -f -- "$FAKE/esp-mounted-ro" ;;
                esac
            done
            rmdir -- "$target" && ln -s "$ESP" "$target"
            ;;
        '-t overlay overlay -o lowerdir='*)
            lower=${5#lowerdir=}
            lower=${lower%%,*}
            if [[ $lower != "$target" ]]; then
                cp -a -- "$lower/." "$target/"
            fi
            printf 'rw %s\n' "$target" >> "$FAKE/mounts"
            ;;
        '-t proc '* | '-t sysfs '* | '-t efivarfs '* | '-t devtmpfs '* | \
            '-t tmpfs -o mode=0755,nosuid,nodev run '* | '-t tmpfs -o mode=1777,'*) ;;
        *) return 1 ;;
    esac
}

umount() {
    printf 'umount %s\n' "$*" >> "$CALLS"
    case "$*" in
        "-R -- $RUN_DIR/"*)
            if [[ -f $FAKE/umount-fails ]]; then
                echo "umount: ${*: -1}: target is busy." >&2
                return 32
            fi
            rm -rf -- "${*: -1}" && mkdir -- "${*: -1}"
            ;;
        "-R $SYSROOT")
            if [[ -f $FAKE/sysroot-busy ]]; then
                echo "umount: $SYSROOT: target is busy." >&2
                return 32
            fi
            ;;
        *) return 1 ;;
    esac
}

mountpoint() {
    [[ -d ${*: -1} ]]
}

# True unless the innermost mount of $FAKE/mounts that holds the path $1 is
# read-only
fake_writable() {
    awk -v path="$1" '
        path == $2 || index(path, $2 "/") == 1 { if (length($2) >= len) { len = length($2); ro = ($1 == "ro") } }
        END { exit ro }' "$FAKE/mounts" 2>/dev/null
}

findmnt() {
    printf 'findmnt %s\n' "$*" >> "$CALLS"
    case "$*" in
        '--fstab '*) /usr/bin/findmnt "$@" ;;
        "-nvP -o SOURCE,FSTYPE,FSROOT --mountpoint $SYSROOT") cat "$FAKE/sysroot-findmnt" ;;
        "-nvo SOURCE --mountpoint $RB_WORK/esp") cat "$FAKE/esp-source" ;;
        *) return 1 ;;
    esac
}

# lsblk of the fake disk /dev/vda: the ESP's partition is on it, its
# partition types are in $FAKE/parttypes
lsblk() {
    printf 'lsblk %s\n' "$*" >> "$CALLS"
    case "$*" in
        "-ndpo PKNAME -- $(cat "$FAKE/esp-source")") echo /dev/vda ;;
        '-nro PARTTYPE -- /dev/vda') cat "$FAKE/parttypes" ;;
        *) return 1 ;;
    esac
}

# A read-only ESP: its device is write-protected ($FAKE/esp-ro) or it is
# mounted read-only
touch() {
    if [[ ( -f $FAKE/esp-ro || -f $FAKE/esp-mounted-ro ) && $1 == */.arch-recovery-write-test ]]; then
        echo "touch: cannot touch '$1': Read-only file system" >&2
        return 1
    fi
    command touch "$@"
}

# btrfs on the fake disk. A snapshot is a writable copy with empty
# directories for its nested subvolumes. A read-only subvolume has a file
# .ro. One with a file .received was received and Btrfs keeps it read-only.
btrfs() {
    printf 'btrfs %s\n' "$*" >> "$CALLS"
    [[ $1 != -q ]] || shift
    case "$1 $2" in
        'subvolume snapshot')
            [[ ! -f $FAKE/snapshot-fails && ! -e $4 ]] && cp -a -- "$3" "$4" && rm -f -- "$4/.ro" &&
                empty_nested "$4"
            ;;
        'subvolume list') [[ $3 == -o ]] && list_nested "$4" ;;
        'subvolume delete')
            if [[ -n $(find "$3" -mindepth 2 -name .subvol) ]]; then
                echo "ERROR: Could not destroy subvolume: Directory not empty" >&2
                return 1
            fi
            rm -rf -- "$3"
            ;;
        'property get')
            if [[ -e $4/.ro ]]; then
                echo ro=true
            else
                echo ro=false
            fi
            ;;
        'property set')
            if [[ $6 == true ]]; then
                touch "$4/.ro"
            elif [[ -e $4/.received ]]; then
                echo 'ERROR: cannot flip ro->rw with received_uuid set' >&2
                return 1
            else
                rm -f -- "$4/.ro"
            fi
            ;;
        *) return 1 ;;
    esac
}

empty_nested() {
    local dir
    find "$1" -mindepth 2 -name .subvol -printf '%h\n' | LC_ALL=C sort | while IFS= read -r dir; do
        if [[ -d $dir ]]; then
            rm -rf -- "$dir" && mkdir -- "$dir"
        fi
    done
}

# "btrfs subvolume list -o": the subvolumes nested directly in $1, with
# their paths from the top level
list_nested() {
    local top root dir p skip
    local -a found=()
    top=$(realpath "$FAKE/top")
    root=$(realpath "$1")
    while IFS= read -r dir; do
        skip=
        for p in "${found[@]}"; do
            [[ $dir != "$p"/* ]] || skip=1
        done
        [[ -z $skip ]] || continue
        found+=("$dir")
        printf 'ID %d gen 1 top level 256 path %s\n' "$((300 + ${#found[@]}))" "${dir#"$top"/}"
    done < <(find "$root" -mindepth 2 -name .subvol -printf '%h\n' | LC_ALL=C sort)
}

# chroot into a fake system tree, logged as chroot on one line: mkinitcpio's
# pacman hook copies each kernel to /boot and writes a UKI "uki <version>".
# lsinitcpio reads such files. sbctl answers from $FAKE/sbctl-status-<name
# of the root directory> (else $FAKE/tree-sbctl-status) and signs with a
# line. As sbctl 0.18 it updates its database when it signs a file listed
# there. It fails on an initramfs image, which is no PE file. bash runs with
# a clean environment, its arguments below /etc are below the root. It is
# missing when $FAKE/tree-bash-missing exists.
fake_chroot() {
    local root=$1 arg
    local -a args=()
    shift
    printf 'chroot %s %s\n' "$root" "${*//$'\n'/ }" >> "$CALLS"
    case $1 in
        bash)
            if [[ -f $FAKE/tree-bash-missing ]]; then
                echo "chroot: failed to run command 'bash': No such file or directory" >&2
                return 127
            fi
            for arg in "${@:2}"; do
                [[ $arg != /etc/* ]] || arg=$root$arg
                args+=("$arg")
            done
            env -i PATH="$PATH" bash "${args[@]}"
            ;;
        /usr/share/libalpm/scripts/mkinitcpio) [[ $2 == install ]] && fake_mkinitcpio_hook "$root" ;;
        lsinitcpio) fake_lsinitcpio "$root$2" ;;
        sbctl)
            case $2 in
                status) cat "$FAKE/sbctl-status-${root##*/}" 2>/dev/null || cat "$FAKE/tree-sbctl-status" ;;
                sign)
                    if [[ -f $FAKE/sign-fails ]]; then
                        return 1
                    fi
                    if [[ $(head -c 9 "$root$3") == initramfs ]]; then
                        echo 'failed reading PE file: EOF' >&2
                        return 1
                    fi
                    echo signed >> "$root$3"
                    if grep -qF "\"$3\"" "$root/var/lib/sbctl/files.json" 2>/dev/null &&
                        ! fake_writable "$root/var/lib/sbctl"; then
                        echo 'open /var/lib/sbctl/files.json: read-only file system' >&2
                        return 1
                    fi
                    ;;
                *) return 1 ;;
            esac
            ;;
        *) return 127 ;;
    esac
}

# mkinitcpio's pacman hook. It writes an initramfs image
# initramfs-<pkgbase>.img too when $FAKE/mkinitcpio-image exists (a preset
# with default_image). It fails without an image when
# $FAKE/mkinitcpio-fails exists. It fails after the images with an error (as
# a HOOKS entry whose package is gone) when $FAKE/mkinitcpio-errors exists.
# The kernel version in $FAKE/mkinitcpio-skip gets no image then.
fake_mkinitcpio_hook() {
    local root=$1 line kver pkgbase skip
    if [[ -f $FAKE/mkinitcpio-fails ]]; then
        echo "==> ERROR: Hook 'bogus' cannot be found" >&2
        return 1
    fi
    skip=$(cat "$FAKE/mkinitcpio-skip" 2>/dev/null) || :
    while IFS= read -r line; do
        kver=${line#usr/lib/modules/}
        kver=${kver%/vmlinuz}
        [[ $kver != "$skip" ]] || continue
        read -r pkgbase < "$root/usr/lib/modules/$kver/pkgbase"
        mkdir -p "$root/boot/EFI/Linux"
        cp "$root/usr/lib/modules/$kver/vmlinuz" "$root/boot/vmlinuz-$pkgbase"
        printf 'uki %s\n' "$kver" > "$root/boot/EFI/Linux/arch-$pkgbase.efi"
        if [[ -f $FAKE/mkinitcpio-image ]]; then
            printf 'initramfs %s\n' "$kver" > "$root/boot/initramfs-$pkgbase.img"
        fi
        printf 'built %s\n' "$kver" >> "$CALLS"
    done
    if [[ -f $FAKE/mkinitcpio-errors ]]; then
        printf '%s\n' "==> ERROR: Hook 'plymouth' cannot be found" \
            '==> WARNING: errors were encountered during the build. The image may not be complete.' >&2
        return 1
    fi
}

fake_lsinitcpio() {
    local kind kver
    if ! read -r kind kver < "$1" 2>/dev/null || [[ $kind != uki && $kind != initramfs ]]; then
        echo "==> ERROR: '$1' is not a valid initcpio image" >&2
        return 1
    fi
    printf '%s\n' bin buildconfig usr/ usr/lib/ "usr/lib/modules/$kver/" "usr/lib/modules/$kver/modules.dep"
}

# mv: the first (1) or second (2) rename of the root swap fails when
# $FAKE/mv-fails holds that number. As Btrfs, it moves no read-only
# subvolume to another directory.
mv() {
    local step src=${*: -2:1} dest=${*: -1}
    step=$(cat "$FAKE/mv-fails" 2>/dev/null) || :
    if [[ $step == 1 && $* == "-T -- $RB_WORK/top/@ $RB_WORK/top/@.old-"* ]] ||
        [[ $step == 2 && $* == "-T -- $RB_WORK/top/@.new-"*" $RB_WORK/top/@" ]]; then
        echo "mv: cannot move '$3': Device or resource busy" >&2
        return 1
    fi
    if [[ -e $src/.ro && ${src%/*} != "${dest%/*}" ]]; then
        echo "mv: cannot move '$src' to '$dest': Read-only file system" >&2
        return 1
    fi
    command mv "$@"
}

# The rollback after the question, without the question on mkinitcpio's
# errors
roll_back() {
    rollback_stage && rollback_apply
}

# roll_back with stdout and stderr on /dev/full: the terminal went away
# after the question
apply_unheard() {
    roll_back > /dev/full 2>&1
}

# Run the command with its stdout on a pipe that nobody reads. The reading
# end, opened first, lets the writing end open without a wait.
unread() {
    local fifo=$BATS_TEST_TMPDIR/pipe r w
    mkfifo "$fifo"
    exec {r}<> "$fifo"
    exec {w}> "$fifo"
    exec {r}<&-
    "$@" >&"$w"
}

# Line number of the first call that matches the ERE $1
call_line() {
    grep -nE -- "$1" "$CALLS" | head -n 1 | cut -d: -f1
}

# fzf of sysroot.bash. The pane of each rollback screen (its log) also goes
# to $FAKE/screens.
eval "$(declare -f fzf | sed '1s/^fzf /sysroot_fzf /')"
fzf() {
    if [[ -n ${ROLLBACK_LOG-} ]]; then
        cat "$ROLLBACK_LOG" >> "$FAKE/screens"
    fi
    sysroot_fzf "$@"
}

@test "is_subvolume: a plain directory is none" {
    unset -f is_subvolume
    . "$REPO/lib/rollback.sh"
    run ! is_subvolume "$FAKE/top/@"
}

@test "rollback_begin: the top level read-only in a tmpfs working directory" {
    rollback_begin /dev/vda2
    [[ $RB_WORK == "$RUN_DIR/arch-recovery-rollback."* ]]
    called "^mount -t tmpfs -o mode=0700 arch-recovery $RB_WORK\$"
    called "^mount -o ro,subvolid=5 /dev/vda2 $RB_WORK/top\$"
    [ -f "$RB_WORK/top/@/.subvol" ]
}

@test "rollback_begin: one rollback at a time, rollback_end releases the lock and the mounts" {
    local work
    rollback_begin /dev/vda2
    work=$RB_WORK
    # shellcheck disable=SC2016 # expanded by the inner bash
    run bash -c '. "$1/lib/common.sh"; . "$1/lib/rollback.sh"; RUN_DIR=$2; rollback_begin /dev/vda2' \
        _ "$REPO" "$RUN_DIR"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: another rollback is running" ]
    rollback_end
    called "^umount -R -- $work\$"
    [ ! -e "$work" ]
    [ -z "$RB_WORK" ]
    rollback_begin /dev/vda2
}

@test "rollback_end: a mount that stays is reported, the directory stays" {
    rollback_begin /dev/vda2
    touch "$FAKE/umount-fails"
    run rollback_end
    [[ $output == *"file systems of the rollback stay mounted below $RUN_DIR/"*"target is busy."* ]]
    [ -d "$RB_WORK" ]
}

@test "rollback_target: the snapshot of the root, with a kernel" {
    begin 4
    [ "$RB_ROOT" = @ ]
    [ "$RB_NUM" = 4 ]
}

@test "rollback_target: no such snapshot, no kernel in it, no root subvolume" {
    rollback_begin /dev/vda2
    run rollback_target @ 9
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: snapshot #9 was not found in @/.snapshots" ]
    rm "$FAKE/top/@/.snapshots/5/snapshot/usr/lib/modules/7.3.6-arch1-2/pkgbase"
    run rollback_target @ 5
    [ "$output" = "arch-recovery: snapshot #5 holds no kernel" ]
    run rollback_target '' 5
    [ "$output" = "arch-recovery: the root is no Btrfs subvolume below the top level" ]
    run rollback_target @ '5/../4'
    [ "$status" -eq 1 ]
}

@test "lacks_package: a snapshot without this package in its pacman database" {
    local s=$FAKE/top/@/.snapshots
    lacks_package "$s/4/snapshot"
    run ! lacks_package "$s/5/snapshot"
    # Another package with this name as prefix is not this one
    mkdir "$s/4/snapshot/var/lib/pacman/local/arch-recovery-git-0.1.r2-1"
    lacks_package "$s/4/snapshot"
    # No pacman database: nothing to say
    rm -r "$s/4/snapshot/var/lib/pacman"
    run ! lacks_package "$s/4/snapshot"
}

@test "rollback_summary: number, date and path first, then description, kernels and that the old root stays" {
    begin 5
    run rollback_summary
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = 'Snapshot: #5, 2026-12-01 21:59' ]
    [ "${lines[1]}" = 'Path: @/.snapshots/5/snapshot' ]
    [ "${lines[2]}" = 'Description: linux openssl openssl-3' ]
    [ "${lines[3]}" = 'Kernels: linux 7.3.6-arch1-2' ]
    [[ ${lines[4]} == 'The current root is kept as the read-only snapshot "before rollback to #5",'* ]]
    [[ $output != *lacks* ]]
}

@test "rollback_summary: the date in the root's time zone, a warning when the package is missing" {
    cp /usr/share/zoneinfo/Europe/Berlin "$FAKE/top/@/etc/zone"
    ln -s zone "$FAKE/top/@/etc/localtime"
    begin 4
    run rollback_summary
    [ "${lines[0]}" = 'Snapshot: #4, 2026-12-01 22:59' ]
    [ "${lines[2]}" = 'Description: pacman -Syu' ]
    [ "${lines[5]}" = 'The snapshot lacks the arch-recovery package. Install it again after the rollback, else updates no longer reach the recovery.' ]
}

@test "mount_esp: the ESP of the snapshot's fstab, with its options, writable" {
    begin 4
    mount_esp "$FAKE/top/@/.snapshots/4/snapshot"
    called "^mount -t vfat -o rw,relatime,fmask=0177,dmask=0077,codepage=437,iocharset=ascii,shortname=mixed,utf8,errors=remount-ro,rw UUID=FFB9-027A $RB_WORK/esp\$"
    [ ! -e "$ESP/.arch-recovery-write-test" ]
}

@test "mount_esp: an ESP that the snapshot's fstab mounts read-only is written all the same" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot
    sed -i 's/[[:space:]]rw,relatime,fmask/ ro,relatime,fmask/' "$tree/etc/fstab"
    grep -qE '[[:space:]]/boot[[:space:]].*[[:space:]]ro,relatime,' "$tree/etc/fstab"
    begin 4
    mount_esp "$tree"
    called "^mount -t vfat -o ro,relatime,.*,errors=remount-ro,rw UUID=FFB9-027A $RB_WORK/esp\$"
}

@test "mount_esp: stops when the ESP is not writable" {
    begin 4
    touch "$FAKE/esp-ro"
    run mount_esp "$FAKE/top/@/.snapshots/4/snapshot"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the ESP UUID=FFB9-027A is not writable" ]
}

@test "mount_esp: no ESP at /boot in the fstab or one that does not mount" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot
    begin 4
    touch "$FAKE/esp-mount-fails"
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [[ $output == *"mounting the ESP UUID=FFB9-027A failed" ]]
    # A /boot that is no ESP stops it, also with the ESP that the machine booted from
    fake_loader_esp
    sed -i 's|^UUID=FFB9-027A\([[:space:]]*/boot[[:space:]]*\)vfat|UUID=FFB9-027A\1ext4|' "$tree/etc/fstab"
    grep -qE '[[:space:]]/boot[[:space:]]+ext4' "$tree/etc/fstab"
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts no ESP (vfat) at /boot" ]
}

# The EFI variable in which systemd-boot names the ESP it started from,
# recorded in the fixture VM ai45-snapper
fake_loader_esp() {
    mkdir -p "$SYS_EFI/efivars"
    cp "$FIXTURES/ai45-snapper/efivar-LoaderDevicePartUUID.bin" \
        "$SYS_EFI/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
}

@test "mount_esp: without a /boot line in the snapshot's fstab, the ESP that the machine booted from" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot
    sed -i '/[[:space:]]\/boot[[:space:]]/d' "$tree/etc/fstab"
    fake_loader_esp
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 0 ]
    called "^mount -t vfat -o rw PARTUUID=a329698d-7f43-42b6-b6cd-86cfaf5b1f50 $RB_WORK/esp\$"
    [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts nothing at /boot: using the ESP PARTUUID=a329698d-7f43-42b6-b6cd-86cfaf5b1f50 that the machine booted from" ]
    # Not writable: stops as with the fstab's ESP
    rollback_end
    touch "$FAKE/esp-ro"
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "arch-recovery: the ESP PARTUUID=a329698d-7f43-42b6-b6cd-86cfaf5b1f50 is not writable" ]
}

@test "mount_esp: without a /boot line in the snapshot's fstab or the boot loader's word, the ESP of the current root's fstab" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot
    sed -i '/[[:space:]]\/boot[[:space:]]/d' "$tree/etc/fstab"
    sed -i 's/[[:space:]]rw,relatime,fmask/ ro,relatime,fmask/' "$FAKE/top/@/etc/fstab"
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 0 ]
    called "^mount -t vfat -o ro,relatime,.*,errors=remount-ro,rw UUID=FFB9-027A $RB_WORK/esp\$"
    [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts nothing at /boot: using the ESP UUID=FFB9-027A of the current root's /etc/fstab" ]
    # Nowhere
    rollback_end
    sed -i '/[[:space:]]\/boot[[:space:]]/d' "$FAKE/top/@/etc/fstab"
    : > "$CALLS"
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts no ESP (vfat) at /boot" ]
    run ! called '^mount -t vfat'
}

@test "mount_esp: without a /boot line in the snapshot's fstab, stops when the ESP may be elsewhere" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot cur=$FAKE/top/@/etc/fstab dir
    local need='a rollback to a snapshot without a /boot line needs it'
    cp "$cur" "$FAKE/fstab"
    fake_loader_esp
    begin 4
    for dir in /efi /boot/efi; do
        # In the snapshot's fstab (GRUB's place is /boot/efi)
        sed "s|[[:space:]]/boot[[:space:]]| $dir |" "$FAKE/fstab" > "$tree/etc/fstab"
        run mount_esp "$tree"
        [ "$status" -eq 1 ]
        [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts the ESP (vfat) at $dir: $need at /boot" ]
        # In the current root's
        sed '/[[:space:]]\/boot[[:space:]]/d' "$FAKE/fstab" > "$tree/etc/fstab"
        sed "s|[[:space:]]/boot[[:space:]]| $dir |" "$FAKE/fstab" > "$cur"
        run mount_esp "$tree"
        [ "$status" -eq 1 ]
        [ "$output" = "arch-recovery: the current root's /etc/fstab mounts the ESP (vfat) at $dir: $need at /boot" ]
        cp "$FAKE/fstab" "$cur"
    done
    # A /boot in the current root's fstab that is no ESP
    sed 's|\(/boot[[:space:]]*\)vfat|\1ext4|' "$FAKE/fstab" > "$cur"
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the current root's /etc/fstab mounts no ESP (vfat) at /boot: $need there" ]
    cp "$FAKE/fstab" "$cur"
    # The snapshot's kernels in its own /boot, where systemd mounts no ESP
    echo 'kernel 7.3.6-arch1-1' > "$tree/boot/vmlinuz-linux"
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the snapshot's /boot directory is not empty: its ESP is elsewhere" ]
    run ! called '^mount -t vfat'
}

@test "mount_esp: without a /boot line in the snapshot's fstab, stops when it lacks a mount point of the current root's" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot cur=$FAKE/top/@/etc/fstab
    local stop='the restored system would start without what the current root mounts there'
    fake_loader_esp
    # The fstab of the filesystem package, before genfstab
    printf '%s\n' '# Static information about the filesystems.' '# See fstab(5) for details.' '' \
        '# <file system> <dir> <type> <options> <dump> <pass>' > "$tree/etc/fstab"
    # Swap has no mount point
    echo '/swap/swapfile none swap defaults 0 0' >> "$cur"
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts nothing at /, /home, /var/cache/pacman/pkg, /var/log: $stop" ]
    # Without /home. A trailing slash names the same mount point.
    sed -e '/[[:space:]]\/boot[[:space:]]/d' -e '/[[:space:]]\/home[[:space:]]/d' \
        -e 's|[[:space:]]/var/log[[:space:]]| /var/log/ |' "$cur" > "$tree/etc/fstab"
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: the snapshot's /etc/fstab mounts nothing at /home: $stop" ]
    run ! called '^mount -t vfat'
}

@test "mount_esp: without a /boot line in the snapshot's fstab, an XBOOTLDR partition on the ESP's disk stops it" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot
    sed -i '/[[:space:]]\/boot[[:space:]]/d' "$tree/etc/fstab"
    fake_loader_esp
    echo bc13c2ff-59e6-4262-a352-b275fd6f7172 >> "$FAKE/parttypes"
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "${lines[1]}" = "arch-recovery: the disk /dev/vda has an XBOOTLDR partition, which systemd mounts at /boot: a rollback to a snapshot without a /boot line needs the ESP there" ]
    # Partitions that cannot be read
    rollback_end
    rm "$FAKE/parttypes"
    begin 4
    run mount_esp "$tree"
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "arch-recovery: the partitions of the disk of the ESP cannot be read" ]
    # The snapshot's own /boot line needs no such check
    rollback_end
    begin 4
    : > "$CALLS"
    mount_esp "$FAKE/top/@/.snapshots/5/snapshot"
    run ! called '^lsblk'
}

@test "image_kver:the kernel version of an image, read by the tree's lsinitcpio" {
    local tree=$FAKE/top/@/.snapshots/4/snapshot
    echo 'uki 7.3.6-arch1-1' > "$tree/boot/a.efi"
    echo systemd-boot > "$tree/boot/b.efi"
    [ "$(image_kver "$tree" /boot/a.efi)" = 7.3.6-arch1-1 ]
    called "^chroot $tree lsinitcpio /boot/a.efi\$"
    run ! image_kver "$tree" /boot/b.efi
}

@test "boot_dir_files: every file but the recovery's image and addons sorted, with find's tests only those that pass" {
    [ "$(boot_dir_files "$ESP" | tr '\0' '\n')" = "$(printf '%s\n' EFI/BOOT/BOOTX64.EFI \
        EFI/Linux/arch-linux-lts.efi EFI/Linux/arch-linux.efi EFI/Linux/other-linux.efi \
        EFI/systemd/systemd-bootx64.efi initramfs-linux-zen.img loader/loader.conf vmlinuz-linux \
        vmlinuz-linux-lts vmlinuz-linux-zen)" ]
    [ "$(boot_dir_files "$ESP" -name 'vmlinuz-*' | tr '\0' '\n')" = \
        "$(printf '%s\n' vmlinuz-linux vmlinuz-linux-lts vmlinuz-linux-zen)" ]
}

# The preset of the kernel package $1 in the tree $FAKE/tree, from stdin
fake_preset() {
    mkdir -p "$FAKE/tree/etc/mkinitcpio.d"
    cat > "$FAKE/tree/etc/mkinitcpio.d/$1.preset"
}

@test "preset_files: what mkinitcpio's pacman hook removes with the kernel, from presets as archinstall and mkinitcpio write them" {
    # archinstall's
    printf '%s\n' 'ALL_kver="/boot/vmlinuz-linux"' "PRESETS=('default')" \
        '#default_image="/boot/initramfs-linux.img"' 'default_uki="/boot/EFI/Linux/arch-linux.efi"' \
        'default_options="--splash /usr/share/systemd/bootctl/splash-arch.bmp"' | fake_preset linux
    [ "$(preset_files "$FAKE/tree" linux)" = "$(printf '%s\n' /boot/EFI/Linux/arch-linux.efi /boot/vmlinuz-linux)" ]
    # mkinitcpio's template with the fallback, an ALL_uki and a kernel copy of
    # the fallback's own
    printf '%s\n' 'ALL_kver="/boot/vmlinuz-linux"' 'ALL_uki="/boot/EFI/Linux/all.efi"' \
        "PRESETS=('default' 'fallback')" 'default_image="/boot/initramfs-linux.img"' \
        'fallback_image="/boot/initramfs-linux-fallback.img"' 'fallback_kver="/boot/vmlinuz-fb"' \
        'fallback_uki="/boot/EFI/Linux/fb.efi"' 'fallback_options="-S autodetect"' | fake_preset linux
    [ "$(preset_files "$FAKE/tree" linux)" = "$(printf '%s\n' /boot/initramfs-linux.img \
        /boot/EFI/Linux/all.efi /boot/vmlinuz-linux /boot/initramfs-linux-fallback.img \
        /boot/EFI/Linux/fb.efi /boot/vmlinuz-fb)" ]
}

@test "preset_files: the deprecated efi_image, which mkinitcpio builds without a UKI of the preset's own" {
    printf '%s\n' 'ALL_kver="/boot/vmlinuz-linux"' 'ALL_uki="/boot/EFI/Linux/all.efi"' \
        "PRESETS=('default' 'fallback')" 'default_efi_image="/boot/EFI/Linux/arch-linux.efi"' \
        'fallback_uki="/boot/EFI/Linux/fb.efi"' 'fallback_efi_image="/boot/EFI/Linux/unused.efi"' |
        fake_preset linux
    [ "$(preset_files "$FAKE/tree" linux)" = "$(printf '%s\n' /boot/EFI/Linux/arch-linux.efi \
        /boot/EFI/Linux/all.efi /boot/vmlinuz-linux /boot/EFI/Linux/fb.efi /boot/vmlinuz-linux)" ]
}

@test "preset_files: the hook's defaults without PRESETS, nothing of the preset's output or variables" {
    local -a defaults=(/boot/vmlinuz-linux-zen /boot/initramfs-linux-zen.img
        /boot/initramfs-linux-zen-fallback.img)
    mkdir -p "$FAKE/tree"
    [ "$(preset_files "$FAKE/tree" linux-zen)" = "$(printf '%s\n' "${defaults[@]}")" ]
    fake_preset linux-zen < /dev/null
    [ "$(preset_files "$FAKE/tree" linux-zen)" = "$(printf '%s\n' "${defaults[@]}")" ]
    # Under set -u, as the rollback runs, with an unset variable in the preset
    # shellcheck disable=SC2016 # expanded by the preset
    printf '%s\n' 'echo noise' 'ALL_kver="/boot/vmlinuz-$UNSET_IN_PRESET"' "PRESETS=('default' 'bad-name')" \
        'default_image=/boot/x.img' | fake_preset linux-zen
    set -u
    run preset_files "$FAKE/tree" linux-zen
    set +u
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '%s\n' /boot/x.img /boot/vmlinuz-)" ]
    [ -z "${default_image-}" ]
    [ -z "${PRESETS-}" ]
}

@test "preset_files: the tree's bash reads the preset in the tree with a clean environment, as its mkinitcpio" {
    # shellcheck disable=SC2034 # what the preset must not see
    local exported=seen unexported=seen
    export exported
    # shellcheck disable=SC2016 # expanded by the preset
    printf '%s\n' "PRESETS=('default')" \
        'default_uki="/boot/EFI/Linux/$1-${exported-none}-${unexported-none}.efi"' | fake_preset linux
    [ "$(preset_files "$FAKE/tree" linux)" = /boot/EFI/Linux/linux-none-none.efi ]
    called "^chroot $FAKE/tree bash -c .* bash /etc/mkinitcpio.d/linux.preset linux\$"
}

@test "preset_files: the recovery's bash reads the preset when the tree's cannot run" {
    printf '%s\n' 'ALL_kver="/boot/vmlinuz-linux"' "PRESETS=('default')" \
        'default_uki="/boot/EFI/Linux/arch-linux.efi"' | fake_preset linux
    touch "$FAKE/tree-bash-missing"
    run preset_files "$FAKE/tree" linux
    [ "$status" -eq 0 ]
    [ "${lines[-2]}" = /boot/EFI/Linux/arch-linux.efi ]
    [ "${lines[-1]}" = /boot/vmlinuz-linux ]
}

@test "preset_boot_files: the files below /boot of each kernel's preset, relative to /boot" {
    local tree=$FAKE/tree
    fake_tree "$tree" 7.3.6-arch1-1 linux
    fake_tree_kernel "$tree" 6.12.60-1-lts linux-lts
    printf '%s\n' 'ALL_kver="/boot//vmlinuz-linux-lts"' "PRESETS=('default')" \
        'default_uki="/efi/EFI/Linux/arch-linux-lts.efi"' 'default_image="/boot/initramfs-linux-lts.img"' \
        > "$tree/etc/mkinitcpio.d/linux-lts.preset"
    # A preset of no kernel in the tree
    cp "$tree/etc/mkinitcpio.d/linux.preset" "$tree/etc/mkinitcpio.d/linux-zen.preset"
    [ "$(preset_boot_files "$tree")" = "$(printf '%s\n' initramfs-linux.img EFI/Linux/arch-linux.efi \
        vmlinuz-linux initramfs-linux-lts.img vmlinuz-linux-lts)" ]
}

@test "boot_files: the snapshot's kernels stay, those of the current root that it lacks go, files of others stay" {
    local tree=$FAKE/tree
    fake_tree "$tree" 7.3.6-arch1-1 linux
    cp -a "$ESP/." "$tree/boot/"
    # As the tree's presets build it
    printf '%s\n' 'ALL_kver="/boot/vmlinuz"' "PRESETS=('default' 'fallback')" \
        'default_uki="/boot/EFI/Linux/arch-linux.efi"' \
        'fallback_image="/boot/initramfs-linux-fallback.img"' > "$tree/etc/mkinitcpio.d/linux.preset"
    echo 'uki 7.3.6-arch1-1' > "$tree/boot/EFI/Linux/arch-linux.efi"
    echo 'kernel 7.3.6-arch1-1' > "$tree/boot/vmlinuz"
    echo 'initramfs 7.3.6-arch1-1' > "$tree/boot/initramfs-linux-fallback.img"
    # Of no kernel, no preset names it
    echo 'initramfs 5.10.1-1' > "$tree/boot/initramfs"
    # Another installation's UKI of the snapshot's kernel version, its copy
    # of the snapshot's kernel
    echo 'uki 7.3.6-arch1-1' > "$tree/boot/EFI/Linux/other-old.efi"
    echo 'kernel 7.3.6-arch1-1' > "$tree/boot/vmlinuz-other"
    : > "$tree/boot/vmlinuz-empty"
    run boot_files "$tree" "$FAKE/top/@"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '%s\t%s\t%s\n' remove EFI/Linux/arch-linux-lts.efi 6.12.60-1-lts \
        keep EFI/Linux/arch-linux.efi 7.3.6-arch1-1 keep initramfs-linux-fallback.img 7.3.6-arch1-1 \
        keep vmlinuz '' keep vmlinuz-linux '' remove vmlinuz-linux-lts '')" ]
}

@test "boot_files: a preset's path matches the file in any case, the ESP is FAT" {
    local tree=$FAKE/tree cur=$FAKE/top/@
    fake_tree "$tree" 7.3.6-arch1-1 linux
    cp -a "$ESP/." "$tree/boot/"
    sed -i 's|/boot/EFI/Linux/arch-linux-lts.efi|/boot/efi/linux/ARCH-LINUX-LTS.EFI|' \
        "$cur/etc/mkinitcpio.d/linux-lts.preset"
    run boot_files "$tree" "$cur"
    [[ $output == *$'remove\tEFI/Linux/arch-linux-lts.efi\t6.12.60-1-lts'* ]]
}

@test "boot_files: a file to remove that is one to keep in another case stays, the ESP is FAT" {
    local tree=$FAKE/tree cur=$FAKE/top/@
    fake_tree "$tree" 7.3.6-arch1-1 linux
    cp -a "$ESP/." "$tree/boot/"
    # The snapshot's preset names the current root's UKI in another case
    sed -i 's|/boot/EFI/Linux/arch-linux.efi|/boot/EFI/Linux/Arch-Linux.efi|' \
        "$tree/etc/mkinitcpio.d/linux.preset"
    echo 'uki 7.3.6-arch1-1' > "$tree/boot/EFI/Linux/Arch-Linux.efi"
    run boot_files "$tree" "$cur"
    [ "$status" -eq 0 ]
    [[ $output == *$'keep\tEFI/Linux/Arch-Linux.efi\t7.3.6-arch1-1\n'* ]]
    [[ $output != *$'\tEFI/Linux/arch-linux.efi\t'* ]]
    [[ $output == *$'remove\tEFI/Linux/arch-linux-lts.efi\t6.12.60-1-lts\n'* ]]
}

@test "boot_files, is_pe_boot_file: names fold case as in the C locale, also in a Turkish one" {
    local tree=$FAKE/tree cur=$FAKE/top/@ want
    fake_tree "$tree" 7.3.6-arch1-1 linux
    cp -a "$ESP/." "$tree/boot/"
    # The current root's linux-lts UKI in upper case on the ESP
    mv "$tree/boot/EFI/Linux/arch-linux-lts.efi" "$tree/boot/EFI/Linux/ARCH-LINUX-LTS.EFI"
    want=$(boot_files "$tree" "$cur")
    [[ $want == *$'remove\tEFI/Linux/ARCH-LINUX-LTS.EFI\t6.12.60-1-lts'* ]]
    turkish_locale
    [ "$(boot_files "$tree" "$cur")" = "$want" ]
    is_pe_boot_file EFI/Linux/ARCH-LINUX-LTS.EFI
}

@test "boot_files: the recovery's image and addons stay" {
    local tree=$FAKE/tree cur=$FAKE/top/@
    fake_tree "$tree" 7.3.6-arch1-1 linux
    cp -a "$ESP/." "$tree/boot/"
    echo 'uki 6.1.1-1' > "$tree/boot/EFI/Linux/arch-recovery.efi.extra.d/x.addon.efi"
    # Even when a preset names them
    printf '%s\n' "PRESETS=('default')" 'default_uki="/boot/EFI/Linux/arch-recovery.efi"' \
        'default_image="/boot/EFI/Linux/arch-recovery.efi.extra.d/x.addon.efi"' \
        > "$cur/etc/mkinitcpio.d/linux-lts.preset"
    run boot_files "$tree" "$cur"
    [ "$status" -eq 0 ]
    [[ $output != *arch-recovery* ]]
}

@test "changed_boot_files: what differs from the copy of the ESP or is new" {
    local tree=$FAKE/tree
    begin 4
    fake_tree "$tree" 7.3.6-arch1-1 linux
    mkdir "$RB_WORK/orig"
    cp -a "$ESP/." "$RB_WORK/orig/"
    cp -a "$ESP/." "$tree/boot/"
    echo new > "$tree/boot/vmlinuz-linux"
    echo new > "$tree/boot/EFI/Linux/new.efi"
    [ "$(changed_boot_files "$tree")" = "$(printf '%s\n' EFI/Linux/new.efi vmlinuz-linux)" ]
}

@test "changed_boot_files: never the recovery's image and addons" {
    local tree=$FAKE/tree
    begin 4
    fake_tree "$tree" 7.3.6-arch1-1 linux
    mkdir "$RB_WORK/orig"
    cp -a "$ESP/." "$RB_WORK/orig/"
    cp -a "$ESP/." "$tree/boot/"
    echo signed >> "$tree/boot/EFI/Linux/arch-recovery.efi"
    echo signed >> "$tree/boot/EFI/Linux/arch-recovery.efi.extra.d/root.addon.efi"
    echo new > "$tree/boot/EFI/Linux/arch-recovery.efi.extra.d/new.addon.efi"
    [ -z "$(changed_boot_files "$tree")" ]
}

@test "mkinitcpio_install: the root's pacman hook of mkinitcpio, a kernel line each" {
    local tree=$FAKE/tree
    fake_tree "$tree" 7.3.6-arch1-1 linux
    mkdir "$tree/usr/lib/modules/6.12.60-1-lts"
    echo linux-lts > "$tree/usr/lib/modules/6.12.60-1-lts/pkgbase"
    echo 'kernel 6.12.60-1-lts' > "$tree/usr/lib/modules/6.12.60-1-lts/vmlinuz"
    mkinitcpio_install "$tree" 7.3.6-arch1-1 6.12.60-1-lts
    called "^chroot $tree /usr/share/libalpm/scripts/mkinitcpio install\$"
    [ "$(grep '^built' "$CALLS")" = "$(printf 'built %s\n' 7.3.6-arch1-1 6.12.60-1-lts)" ]
}

@test "stage_boot_files: the snapshot's mkinitcpio builds in a copy of the ESP, the ESP stays" {
    local before
    before=$(manifest)
    begin 4
    run stage_boot_files
    [ "$status" -eq 0 ]
    [ "$(manifest)" = "$before" ]
    called "^mount -o ro,subvol=/@/.snapshots/4/snapshot /dev/vda2 $RB_WORK/snap\$"
    called "^mount -t overlay overlay -o lowerdir=$RB_WORK/orig,upperdir=$RB_WORK/upper,workdir=$RB_WORK/ovl $RB_WORK/snap/boot\$"
    called "^chroot $RB_WORK/snap /usr/share/libalpm/scripts/mkinitcpio install\$"
    [ "$(grep '^built' "$CALLS")" = 'built 7.3.6-arch1-1' ]
    # The API file systems are there before the build
    (( $(call_line "^mount -t tmpfs .* $RB_WORK/snap/tmp\$") < $(call_line '^chroot .* install$') ))
    [ "$(cat "$RB_WORK/install")" = "$(printf '%s\n' EFI/Linux/arch-linux.efi vmlinuz-linux)" ]
    [ "$(cat "$RB_WORK/remove")" = "$(printf '%s\n' EFI/Linux/arch-linux-lts.efi vmlinuz-linux-lts)" ]
    [[ $output == *"EFI/Linux/arch-linux-lts.efi belongs to no kernel of the snapshot and goes from the ESP"* ]]
    run ! called 'sbctl sign'
}

@test "stage_boot_files: signs the kept kernels with the snapshot's sbctl when it wants to" {
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    # What the fresh /sys shows on a UEFI machine
    mkdir -p "$FAKE/top/@/.snapshots/4/snapshot/sys/firmware/efi/efivars"
    begin 4
    stage_boot_files
    # sbctl reads Secure Boot's state from the EFI variables
    (( $(call_line "^mount -t efivarfs .* $RB_WORK/snap/sys/firmware/efi/efivars\$") <
        $(call_line 'sbctl status') ))
    called "^chroot $RB_WORK/snap sbctl sign /boot/EFI/Linux/arch-linux.efi\$"
    called "^chroot $RB_WORK/snap sbctl sign /boot/vmlinuz-linux\$"
    run ! called 'sbctl sign .*(lts|recovery|other|zen)'
    [ "$(tail -n 1 "$RB_WORK/snap/boot/EFI/Linux/arch-linux.efi")" = signed ]
    # The current root's sbctl stays out of it
    run ! called "$RB_WORK/cur"
    [ ! -e "$RB_WORK/old-root-keys" ]
}

@test "stage_boot_files: the UKIs of presets with the deprecated efi_image are signed or removed" {
    local file
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    for file in "$FAKE"/top/@/etc/mkinitcpio.d/*.preset "$FAKE"/top/@/.snapshots/4/snapshot/etc/mkinitcpio.d/*.preset; do
        sed -i 's/^default_uki=/default_efi_image=/' "$file"
    done
    begin 4
    run stage_boot_files
    [ "$status" -eq 0 ]
    called "^chroot $RB_WORK/snap sbctl sign /boot/EFI/Linux/arch-linux.efi\$"
    [ "$(cat "$RB_WORK/remove")" = "$(printf '%s\n' EFI/Linux/arch-linux-lts.efi vmlinuz-linux-lts)" ]
}

@test "stage_boot_files: another installation's files stay as they are, also of the snapshot's kernel version" {
    local before
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    before=$(foreign_sums)
    begin 5
    run stage_boot_files
    [ "$status" -eq 0 ]
    [ "$(cat "$RB_WORK/install")" = "$(printf '%s\n' EFI/Linux/arch-linux.efi vmlinuz-linux)" ]
    [ "$(cat "$RB_WORK/remove")" = "$(printf '%s\n' EFI/Linux/arch-linux-lts.efi vmlinuz-linux-lts)" ]
    run ! called 'sbctl sign .*(other|zen)'
    [ "$(cd "$RB_WORK/snap/boot" && md5sum EFI/Linux/other-linux.efi vmlinuz-linux-zen \
        initramfs-linux-zen.img)" = "$before" ]
}

@test "is_pe_boot_file: kernels and UKIs, in any case of .efi, no initramfs images" {
    local file
    for file in vmlinuz vmlinuz-linux EFI/Linux/arch-linux.efi EFI/Linux/ARCH.EFI; do
        is_pe_boot_file "$file"
    done
    for file in initramfs initramfs-linux.img initramfs-linux-fallback.img vmlinuz-; do
        run ! is_pe_boot_file "$file"
    done
}

@test "stage_boot_files: signs the kernels and UKIs, not an initramfs image of the snapshot's kernel" {
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    touch "$FAKE/mkinitcpio-image"
    begin 4
    run stage_boot_files
    [ "$status" -eq 0 ]
    grep -qxF $'keep\tinitramfs-linux.img\t7.3.6-arch1-1' "$RB_WORK/files"
    called "^chroot $RB_WORK/snap sbctl sign /boot/EFI/Linux/arch-linux.efi\$"
    called "^chroot $RB_WORK/snap sbctl sign /boot/vmlinuz-linux\$"
    run ! called 'sbctl sign .*initramfs'
    [ "$(cat "$RB_WORK/install")" = "$(printf '%s\n' EFI/Linux/arch-linux.efi initramfs-linux.img vmlinuz-linux)" ]
}

@test "stage_boot_files: the current root's sbctl signs when the snapshot has no keys" {
    local before
    echo '{"installed":false,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/sbctl-status-cur"
    # Its database lists the UKI: it is updated in memory
    mkdir -p "$FAKE/top/@/var/lib/sbctl"
    printf '{"%s": {}}\n' /boot/EFI/Linux/arch-linux.efi > "$FAKE/top/@/var/lib/sbctl/files.json"
    before=$(manifest)
    begin 4
    stage_boot_files
    called "^mount -o ro,subvol=/@ /dev/vda2 $RB_WORK/cur\$"
    called "^mount --bind $RB_WORK/snap/boot $RB_WORK/cur/boot\$"
    called "^chroot $RB_WORK/cur sbctl sign /boot/EFI/Linux/arch-linux.efi\$"
    called "^chroot $RB_WORK/cur sbctl sign /boot/vmlinuz-linux\$"
    run ! called "^chroot $RB_WORK/snap sbctl sign"
    [ "$(tail -n 1 "$RB_WORK/snap/boot/EFI/Linux/arch-linux.efi")" = signed ]
    [ -e "$RB_WORK/old-root-keys" ]
    [ "$(manifest)" = "$before" ]
}

@test "stage_boot_files: the snapshot's sbctl updates its database in memory, the snapshot stays" {
    local before snap=$FAKE/top/@/.snapshots/4/snapshot
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    mkdir -p "$snap/var/lib/sbctl"
    printf '{"%s": {}}\n' /boot/EFI/Linux/arch-linux.efi > "$snap/var/lib/sbctl/files.json"
    before=$(manifest)
    begin 4
    run stage_boot_files
    [ "$status" -eq 0 ]
    called "^mount -t overlay overlay -o lowerdir=$RB_WORK/snap/var,upperdir=$RB_WORK/snap-var,workdir=$RB_WORK/snap-var-work $RB_WORK/snap/var\$"
    called "^chroot $RB_WORK/snap sbctl sign /boot/EFI/Linux/arch-linux.efi\$"
    [ "$(manifest)" = "$before" ]
}

@test "stage_boot_files: a failed build or signature stops it" {
    begin 4
    touch "$FAKE/mkinitcpio-fails"
    run stage_boot_files
    [ "$status" -eq 1 ]
    [[ $output == *"Hook 'bogus' cannot be found"*"building the boot files failed" ]]
    rollback_end
    rm "$FAKE/mkinitcpio-fails"
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    touch "$FAKE/sign-fails"
    begin 4
    run stage_boot_files
    [ "$status" -eq 1 ]
    [[ $output == *"signing EFI/Linux/arch-linux.efi failed" ]]
}

@test "stage_boot_files: mkinitcpio's errors after the images are shown last, the user decides" {
    local before
    before=$(manifest)
    touch "$FAKE/mkinitcpio-errors"
    begin 4
    run stage_boot_files
    [ "$status" -eq 2 ]
    [ "${lines[-2]}" = "arch-recovery: the snapshot's mkinitcpio reported errors, its boot files may be incomplete:" ]
    [ "${lines[-1]}" = "==> ERROR: Hook 'plymouth' cannot be found" ]
    [ "$(cat "$RB_WORK/install")" = "$(printf '%s\n' EFI/Linux/arch-linux.efi vmlinuz-linux)" ]
    [ "$(manifest)" = "$before" ]
}

@test "stage_boot_files: mkinitcpio's errors and a kernel without an image stop it" {
    local snap=$FAKE/top/@/.snapshots/4/snapshot
    mkdir "$snap/usr/lib/modules/6.12.61-1-lts"
    echo linux-lts > "$snap/usr/lib/modules/6.12.61-1-lts/pkgbase"
    echo 'kernel 6.12.61-1-lts' > "$snap/usr/lib/modules/6.12.61-1-lts/vmlinuz"
    touch "$FAKE/mkinitcpio-errors"
    echo 6.12.61-1-lts > "$FAKE/mkinitcpio-skip"
    begin 4
    run stage_boot_files
    [ "$status" -eq 1 ]
    [ "${lines[-1]}" = "arch-recovery: building the boot files failed" ]
}

@test "install_boot_files: the new files, then the old kernels deleted, undone by restore_boot_files" {
    local before
    before=$(manifest)
    begin 4
    stage_boot_files > /dev/null
    install_boot_files
    [ "$(cat "$ESP/vmlinuz-linux")" = 'kernel 7.3.6-arch1-1' ]
    [ "$(cat "$ESP/EFI/Linux/arch-linux.efi")" = 'uki 7.3.6-arch1-1' ]
    [ ! -e "$ESP/vmlinuz-linux-lts" ]
    [ ! -e "$ESP/EFI/Linux/arch-linux-lts.efi" ]
    [ "$(cat "$ESP/EFI/Linux/arch-recovery.efi")" = 'uki 7.3.5-arch1-1' ]
    [ -f "$ESP/EFI/Linux/other-linux.efi" ]
    [ -f "$ESP/vmlinuz-linux-zen" ]
    [ -z "$(find "$ESP" -name '*.new')" ]
    echo 'uki 7.3.6-arch1-1' > "$RB_WORK/snap/boot/EFI/Linux/added.efi"
    echo EFI/Linux/added.efi >> "$RB_WORK/install"
    install_boot_files
    restore_boot_files
    [ "$(manifest)" = "$before" ]
}

@test "restore_boot_files: the copy's file that an installed one replaced in another case comes back" {
    begin 4
    mkdir -p "$RB_WORK/orig/efi/Linux" "$RB_WORK/snap/boot/EFI/Linux"
    ln -s "$ESP" "$RB_WORK/esp"
    echo 'uki 7.3.6-arch1-2' > "$RB_WORK/orig/efi/Linux/arch-linux.efi"
    echo 'uki 7.3.6-arch1-1' > "$RB_WORK/snap/boot/EFI/Linux/Arch-Linux.efi"
    echo EFI/Linux/Arch-Linux.efi > "$RB_WORK/install"
    : > "$RB_WORK/remove"
    install_boot_files
    [ "$(cat "$ESP/EFI/Linux/Arch-Linux.efi")" = 'uki 7.3.6-arch1-1' ]
    # On FAT this is the file efi/Linux/arch-linux.efi
    restore_boot_files
    [ "$(cat "$ESP/EFI/Linux/Arch-Linux.efi")" = 'uki 7.3.6-arch1-2' ]
}

@test "nested_paths: the subvolumes nested in @ as btrfs lists them, relative to @" {
    run nested_paths @ < "$FIXTURES/ai45-snappac-used/btrfs-subvolume-list-o.txt"
    [ "$output" = "$(printf '%s\n' var/lib/portables var/lib/machines .snapshots)" ]
    run nested_paths @ < <(cat "$FIXTURES/ai45-snappac-used/btrfs-subvolume-list-o.txt"
        echo 'ID 264 gen 21 top level 256 path @/var/lib/arch-recovery')
    [ "${lines[3]}" = var/lib/arch-recovery ]
    run nested_paths @.old-x < "$FIXTURES/ai45-snappac-used/btrfs-subvolume-list-o.txt"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "make_parents: the missing parents with the mode and owner of the old root's" {
    local from=$FAKE/from to=$FAKE/to
    mkdir -p "$from/var/lib/incus/storage-pools/default" "$to/var/lib"
    chmod 711 "$from/var/lib/incus"
    chmod 700 "$from/var/lib/incus/storage-pools"
    if (( EUID == 0 )); then
        chown 1234:5678 "$from/var/lib/incus/storage-pools"
    fi
    chmod 750 "$to/var/lib"
    make_parents "$from" "$to" var/lib/incus/storage-pools/default
    [ "$(stat -c %a "$to/var/lib/incus")" = 711 ]
    [ "$(stat -c '%a %u:%g' "$to/var/lib/incus/storage-pools")" = \
        "$(stat -c '%a %u:%g' "$from/var/lib/incus/storage-pools")" ]
    # Existing parents and the subvolume's own place are left alone
    [ "$(stat -c %a "$to/var/lib")" = 750 ]
    [ ! -e "$to/var/lib/incus/storage-pools/default" ]
}

@test "make_parents: stops on a parent that is a symlink" {
    local from=$FAKE/from to=$FAKE/to
    mkdir -p "$from/var/lib/incus/storage-pools" "$to/var/lib" "$FAKE/elsewhere"
    ln -s "$FAKE/elsewhere" "$to/var/lib/incus"
    run make_parents "$from" "$to" var/lib/incus/storage-pools/default
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: var/lib/incus is a symlink in the new root" ]
    [ -z "$(ls "$FAKE/elsewhere")" ]
}

@test "move_nested: the nested subvolumes to the same paths, in place of empty directories" {
    local top=$FAKE/top
    begin 4
    cp -a "$top/@/.snapshots/4/snapshot" "$top/new"
    run move_nested @ new
    [ "$status" -eq 0 ]
    for dir in .snapshots var/lib/machines var/lib/portables var/lib/arch-recovery; do
        [ -f "$top/new/$dir/.subvol" ]
        [ ! -e "$top/@/$dir" ]
    done
    [ "$(cat "$top/new/var/lib/arch-recovery/arch-recovery.efi")" = image ]
    [ -f "$top/new/.snapshots/4/info.xml" ]
    [[ $output == *"moved the nested subvolume .snapshots to new"* ]]
}

@test "move_nested: a nested subvolume whose parents the snapshot lacks" {
    local top=$FAKE/top
    mkdir -p "$top/@/var/lib/incus/storage-pools/default"
    : > "$top/@/var/lib/incus/storage-pools/default/.subvol"
    begin 4
    cp -a "$top/@/.snapshots/4/snapshot" "$top/new"
    move_nested @ new
    [ -f "$top/new/var/lib/incus/storage-pools/default/.subvol" ]
}

@test "move_nested: a read-only subvolume moves and stays read-only" {
    local top=$FAKE/top
    fake_readonly srv/backup
    begin 4
    cp -a "$top/@/.snapshots/4/snapshot" "$top/new"
    run move_nested @ new
    [ "$status" -eq 0 ]
    [ -f "$top/new/srv/backup/.subvol" ]
    [ -e "$top/new/srv/backup/.ro" ]
    [ ! -e "$top/@/srv/backup" ]
}

@test "rollback_apply: a read-only nested subvolume moves to the new root and stays read-only" {
    fake_readonly srv/backup
    begin 4
    run roll_back
    [ "$status" -eq 0 ]
    [ -e "$FAKE/top/@/srv/backup/.ro" ]
}

@test "rollback_apply: a received read-only subvolume, which Btrfs keeps read-only, is undone" {
    local before
    fake_readonly srv/backup
    : > "$FAKE/top/@/srv/backup/.received"
    before=$(manifest)
    begin 4
    run roll_back
    [ "$status" -eq 1 ]
    [[ $output == *"the read-only subvolume srv/backup cannot be made writable to move it"*"the rollback was undone, the system is as before" ]]
    [ "$(manifest)" = "$before" ]
}

@test "move_nested: stops when a file or a full directory is in the way" {
    local top=$FAKE/top
    begin 4
    cp -a "$top/@/.snapshots/4/snapshot" "$top/new"
    echo data > "$top/new/var/lib/machines/file"
    run move_nested @ new
    [ "$status" -eq 1 ]
    [[ $output == *"arch-recovery: var/lib/machines is in the way in new" ]]
    [ -f "$top/@/var/lib/machines/.subvol" ]
}

@test "next_snapshot_number: after the highest numbered directory" {
    mkdir -p "$FAKE/s"/{1,2,10,x,07}
    [ "$(next_snapshot_number "$FAKE/s")" = 11 ]
    [ "$(next_snapshot_number "$FAKE/empty")" = 1 ]
}

@test "snapper_info: Snapper's info.xml, readable by the picker" {
    local -A info
    snapper_info 6 '2026-12-02 10:00:00' 'before rollback to #4' > "$FAKE/info.xml"
    [ "$(sed -n 1p "$FAKE/info.xml")" = '<?xml version="1.0"?>' ]
    grep -qx '  <cleanup>number</cleanup>' "$FAKE/info.xml"
    read_snapper_info "$FAKE/info.xml" info
    [ "${info[num]}" = 6 ]
    [ "${info[type]}" = single ]
    [ "${info[date]}" = '2026-12-02 10:00:00' ]
    [ "${info[description]}" = 'before rollback to #4' ]
}

@test "keep_old_root: the old root as a snapshot after the highest one" {
    local top=$FAKE/top
    begin 4
    # The state after the swap: the old root without its nested .snapshots
    mv "$top/@" "$top/old"
    mkdir "$top/@"
    : > "$top/@/.subvol"
    mv "$top/old/.snapshots" "$top/@/.snapshots"
    run keep_old_root old
    [ "$status" -eq 0 ]
    [ "$output" = 6 ]
    [ -f "$top/@/.snapshots/6/snapshot/usr/lib/modules/7.3.6-arch1-2/vmlinuz" ]
    [ ! -e "$top/old" ]
    grep -qx '  <description>before rollback to #4</description>' "$top/@/.snapshots/6/info.xml"
    # The picker lists it
    SYSROOT=$top/@ run snapshot_entries
    [[ ${lines[0]} == 6$'\t''#6     '*'  before rollback to #4'$'\t'single$'\t'* ]]
}

@test "keep_old_root: leaves nothing behind when the old root cannot move" {
    begin 4
    run keep_old_root missing
    [ "$status" -eq 1 ]
    [ ! -e "$FAKE/top/@/.snapshots/6" ]
}

@test "rollback_apply: the root becomes a copy of the snapshot, the old root snapshot #6" {
    local top=$FAKE/top home
    home=$(cd "$FAKE" && find top/@home | sort)
    begin 4
    run roll_back
    [ "$status" -eq 0 ]
    [ "$(ls "$top")" = "$(printf '%s\n' @ @home)" ]
    # The root: snapshot 4 with the nested subvolumes of the old root
    [ -f "$top/@/usr/lib/modules/7.3.6-arch1-1/vmlinuz" ]
    [ ! -e "$top/@/usr/lib/modules/7.3.6-arch1-2" ]
    for dir in .snapshots var/lib/machines var/lib/portables var/lib/arch-recovery; do
        [ -f "$top/@/$dir/.subvol" ]
    done
    [ "$(cat "$top/@/var/lib/arch-recovery/arch-recovery.efi")" = image ]
    # snap-pac's lock of the pre snapshot is gone, the snapshot itself unchanged
    [ ! -e "$top/@/var/lib/pacman/db.lck" ]
    [ -e "$top/@/.snapshots/4/snapshot/var/lib/pacman/db.lck" ]
    # The old root, read-only, without its nested subvolumes
    [ -f "$top/@/.snapshots/6/snapshot/usr/lib/modules/7.3.6-arch1-2/vmlinuz" ]
    [ ! -e "$top/@/.snapshots/6/snapshot/.snapshots" ]
    called '^btrfs property set -ts .*/top/@/\.snapshots/6/snapshot ro true$'
    [ "$(cd "$FAKE" && find top/@home | sort)" = "$home" ]
    [[ $output == *"the previous root is snapshot #6 now (before rollback to #4)"*"rolled back to snapshot #4, reboot to start it" ]]
    [[ $output != *sbctl* ]]
}

@test "rollback_apply: says when the restored system has no sbctl keys of its own" {
    echo '{"installed":false,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree-sbctl-status"
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/sbctl-status-cur"
    begin 4
    run roll_back
    [ "$status" -eq 0 ]
    [ "$(tail -n 1 "$ESP/EFI/Linux/arch-linux.efi")" = signed ]
    [[ $output == *"the restored system has no sbctl keys of its own, the boot files are signed with those of the previous root"*"until it has sbctl with these keys, Secure Boot refuses the boot files of its kernel updates"*"rolled back to snapshot #4, reboot to start it" ]]
}

@test "rollback_apply: the snapshot's boot files on the ESP, the recovery's and another installation's stay" {
    local foreign
    foreign=$(foreign_sums)
    begin 4
    roll_back
    [ "$(foreign_sums)" = "$foreign" ]
    [ "$(cat "$ESP/vmlinuz-linux")" = 'kernel 7.3.6-arch1-1' ]
    [ "$(cat "$ESP/EFI/Linux/arch-linux.efi")" = 'uki 7.3.6-arch1-1' ]
    [ ! -e "$ESP/vmlinuz-linux-lts" ]
    [ ! -e "$ESP/EFI/Linux/arch-linux-lts.efi" ]
    [ "$(cat "$ESP/EFI/Linux/arch-recovery.efi")" = 'uki 7.3.5-arch1-1' ]
    [ -f "$ESP/EFI/Linux/arch-recovery.efi.extra.d/root.addon.efi" ]
    [ "$(cat "$ESP/EFI/BOOT/BOOTX64.EFI")" = systemd-boot ]
}

@test "rollback_apply: nothing changes on the disk before the boot files are built" {
    begin 4
    roll_back
    (( $(call_line '^built') < $(call_line '^mount -o remount,rw') ))
    (( $(call_line '^mount -o remount,rw') < $(call_line '^btrfs -q subvolume snapshot') ))
}

@test "rollback_apply: a failed build, remount or snapshot changes nothing" {
    local before flag
    before=$(manifest)
    for flag in mkinitcpio-fails remount-fails snapshot-fails; do
        touch "$FAKE/$flag"
        begin 4
        run roll_back
        [ "$status" -eq 1 ]
        [[ $output == *"nothing was changed" ]]
        rollback_end
        rm "$FAKE/$flag"
        [ "$(manifest)" = "$before" ]
    done
}

@test "rollback_apply: a read-only ESP stops it before anything changes" {
    local before
    before=$(manifest)
    touch "$FAKE/esp-ro"
    begin 4
    run roll_back
    [ "$status" -eq 1 ]
    [[ $output == *"the ESP UUID=FFB9-027A is not writable"*"the rollback stopped, nothing was changed" ]]
    run ! called '^chroot .* install$|^btrfs'
    [ "$(manifest)" = "$before" ]
}

@test "rollback_apply: a rename of the root swap that fails is undone" {
    local before step
    before=$(manifest)
    for step in 1 2; do
        echo "$step" > "$FAKE/mv-fails"
        begin 4
        run roll_back
        [ "$status" -eq 1 ]
        [[ $output == *"Device or resource busy"*"the rollback was undone, the system is as before" ]]
        rollback_end
        [ "$(manifest)" = "$before" ]
    done
}

@test "rollback_apply: a nested subvolume that cannot move is undone" {
    local before
    echo data > "$FAKE/top/@/.snapshots/4/snapshot/var/lib/portables/file"
    before=$(manifest)
    begin 4
    run roll_back
    [ "$status" -eq 1 ]
    [[ $output == *"var/lib/portables is in the way in @"*"the rollback was undone, the system is as before" ]]
    [ "$(manifest)" = "$before" ]
}

@test "rollback_apply: a failed copy to the ESP is undone, the ESP restored" {
    local before
    # A read-only nested subvolume goes back read-only
    fake_readonly srv/backup
    before=$(manifest)
    eval "$(declare -f esp_copy | sed '1s/^esp_copy /real_esp_copy /')"
    # Fails once, at the kernel after the UKI
    # shellcheck disable=SC2329 # called by the library
    esp_copy() {
        if [[ $2 == */vmlinuz-linux && ! -f $FAKE/failed ]]; then
            touch "$FAKE/failed"
            return 1
        fi
        real_esp_copy "$@"
    }
    begin 4
    run roll_back
    [ "$status" -eq 1 ]
    [[ $output == *"the rollback was undone, the system is as before" ]]
    [ "$(manifest)" = "$before" ]
}

@test "rollback_undo: each step back to the state before" {
    local top=$FAKE/top before
    before=$(manifest)
    begin 4
    btrfs -q subvolume snapshot "$top/@/.snapshots/4/snapshot" "$top/@.new-x"
    run rollback_undo 1 @.new-x @.old-x
    [ "$(manifest)" = "$before" ]
    btrfs -q subvolume snapshot "$top/@/.snapshots/4/snapshot" "$top/@.new-x"
    mv "$top/@" "$top/@.old-x"
    run rollback_undo 2 @.new-x @.old-x
    [ "$(manifest)" = "$before" ]
    btrfs -q subvolume snapshot "$top/@/.snapshots/4/snapshot" "$top/@.new-x"
    mv "$top/@" "$top/@.old-x"
    mv "$top/@.new-x" "$top/@"
    move_nested @.old-x @
    run rollback_undo 3 @.new-x @.old-x
    [ "$status" -eq 0 ]
    [ "$(manifest)" = "$before" ]
    btrfs -q subvolume snapshot "$top/@/.snapshots/4/snapshot" "$top/@.new-x"
    mv "$top/@" "$top/@.old-x"
    mv "$top/@.new-x" "$top/@"
    move_nested @.old-x @
    keep_old_root @.old-x
    run rollback_undo 4 @.new-x @.old-x 6
    [ "$status" -eq 0 ]
    [ "$(manifest)" = "$before" ]
}

@test "rollback_apply: interrupted while the ESP is written, the menu lists the old root" {
    local top=$FAKE/top
    # The power goes at the first boot file
    # shellcheck disable=SC2329 # called by the library
    esp_copy() { exit 9; }
    begin 4
    run roll_back
    [ "$status" -eq 9 ]
    [ "$(ls "$top")" = "$(printf '%s\n' @ @home)" ]
    [ -f "$top/@/.snapshots/6/snapshot/usr/lib/modules/7.3.6-arch1-2/vmlinuz" ]
    [ ! -e "$top/@/var/lib/pacman/db.lck" ]
    SYSROOT=$top/@ run snapshot_entries
    [[ ${lines[0]} == 6$'\t''#6     '*'  before rollback to #4'$'\t'single$'\t'* ]]
}

@test "rollback_apply: the old root stays in the top level when it cannot become a snapshot" {
    : > "$FAKE/top/@/.snapshots/6"
    begin 4
    run roll_back
    [ "$status" -eq 0 ]
    [[ $output == *"the previous root stays at @.old-"*" in the top level of the file system"* ]]
    [ -n "$(find "$FAKE/top" -maxdepth 1 -name '@.old-*')" ]
}

@test "rollback_apply: messages that cannot be written change nothing of the rollback" {
    local top=$FAKE/top
    begin 4
    run apply_unheard
    [ "$status" -eq 0 ]
    [ "$(ls "$top")" = "$(printf '%s\n' @ @home)" ]
    for dir in .snapshots var/lib/machines var/lib/portables var/lib/arch-recovery; do
        [ -f "$top/@/$dir/.subvol" ]
    done
    [ -f "$top/@/.snapshots/6/snapshot/usr/lib/modules/7.3.6-arch1-2/vmlinuz" ]
}

@test "rollback_snapshot: the question shows the snapshot, a no changes nothing" {
    local before
    before=$(manifest)
    run rollback_snapshot 4
    [ "$status" -eq 0 ]
    called '^fzf .*--header=Roll back to snapshot #4\? '
    [ "$(sed -n '$p' "$FAKE/fzf-input")" = 'Yes, roll back' ]
    grep -qx 'Path: @/.snapshots/4/snapshot' "$FAKE/screens"
    grep -q '^The snapshot lacks the arch-recovery package' "$FAKE/screens"
    [ "$(manifest)" = "$before" ]
    # Lock, log and working directory are gone
    [ "$(ls "$RUN_DIR")" = arch-recovery-rollback.lock ]
    rollback_begin /dev/vda2
}

@test "rollback_snapshot: question and result keep the snapshot's number and path in view" {
    answer_fzf '^Yes' '^No'
    run rollback_snapshot 4
    [ "$status" -eq 0 ]
    # Each screen shows the end of its text below its first two lines
    [ "$(grep -c -- '--preview-window=down,65%,noinfo,follow,~2 ' "$CALLS")" -eq 2 ]
    called '^fzf .*--header=Roll back to snapshot #4\? .*--preview-window=down,65%,noinfo,follow,~2 '
    called '^fzf .*--header=Rollback done. Reboot now\? .*--preview-window=down,65%,noinfo,follow,~2 '
    # Both texts begin with them
    [ "$(grep -c '^Snapshot: #4, ' "$FAKE/screens")" -eq 2 ]
    [ "$(grep -A1 '^Snapshot: #4, ' "$FAKE/screens" | grep -c '^Path: @/.snapshots/4/snapshot$')" -eq 2 ]
}

@test "rollback_snapshot: rolls back, mounts the restored root at /sysroot, offers a reboot" {
    menu_reboot() { echo menu_reboot >> "$CALLS"; }
    answer_fzf '^Yes' '^No'
    run rollback_snapshot 4
    [ "$status" -eq 0 ]
    [ -f "$FAKE/top/@/usr/lib/modules/7.3.6-arch1-1/vmlinuz" ]
    called '^fzf .*--header=Rollback done. Reboot now\? '
    grep -q 'rolled back to snapshot #4, reboot to start it' "$FAKE/screens"
    (( $(call_line "^umount -R -- $RUN_DIR/") < $(call_line "^umount -R $SYSROOT\$") ))
    called "^mount -o ro,subvol=/@ /dev/vda2 $SYSROOT\$"
    run ! called '^menu_reboot'
    [ "$(ls "$RUN_DIR")" = arch-recovery-rollback.lock ]
    answer_fzf '^Yes' '^Yes'
    run rollback_snapshot 6
    called '^menu_reboot'
}

@test "rollback_snapshot: the log of a failed rollback, nothing changed" {
    local before
    before=$(manifest)
    touch "$FAKE/mkinitcpio-fails"
    answer_fzf '^Yes'
    run rollback_snapshot 4
    [ "$status" -eq 1 ]
    called '^fzf .*--header=The rollback failed '
    grep -q "Hook 'bogus' cannot be found" "$FAKE/screens"
    run ! called "^umount -R $SYSROOT"
    [ "$(manifest)" = "$before" ]
}

@test "rollback_snapshot: mkinitcpio's errors are shown and asked about, a no changes nothing" {
    local before
    before=$(manifest)
    touch "$FAKE/mkinitcpio-errors"
    answer_fzf '^Yes' '^No'
    run rollback_snapshot 4
    [ "$status" -eq 0 ]
    called '^fzf .*--header=The build reported errors. Roll back anyway\? '
    grep -qx "==> ERROR: Hook 'plymouth' cannot be found" "$FAKE/screens"
    [ "$(manifest)" = "$before" ]
    [ "$(ls "$RUN_DIR")" = arch-recovery-rollback.lock ]
}

@test "rollback_snapshot: rolls back despite mkinitcpio's errors when told to" {
    touch "$FAKE/mkinitcpio-errors"
    answer_fzf '^Yes' '^Yes' '^No'
    run rollback_snapshot 4
    [ "$status" -eq 0 ]
    [ -f "$FAKE/top/@/usr/lib/modules/7.3.6-arch1-1/vmlinuz" ]
    called '^fzf .*--header=Rollback done. Reboot now\? '
}

@test "rollback_snapshot: a rollback that cannot start says why" {
    run rollback_snapshot 9
    [ "$status" -eq 1 ]
    called '^fzf .*--header=The rollback cannot start '
    grep -qx 'arch-recovery: snapshot #9 was not found in @/.snapshots' "$FAKE/screens"
    printf '%s\n' 'SOURCE="/dev/vda2" FSTYPE="ext4" FSROOT="/"' > "$FAKE/sysroot-findmnt"
    run rollback_snapshot 4
    grep -qxF "arch-recovery: the root at $SYSROOT is not on Btrfs" "$FAKE/screens"
}

@test "rollback_snapshot: a restored root that cannot be mounted is in the log" {
    touch "$FAKE/sysroot-busy"
    answer_fzf '^Yes' '^No'
    run rollback_snapshot 4
    [ "$status" -eq 0 ]
    grep -q "target is busy" "$FAKE/screens"
    grep -q "the restored root could not be mounted at $SYSROOT, reboot before the next action" "$FAKE/screens"
}

@test "rollback_snapshot: keyboard signals cannot stop the rollback halfway" {
    fake_apply
    answer_fzf '^Yes' '^No'
    run rollback_snapshot 4
    local sig
    for sig in SIGINT SIGQUIT SIGTSTP SIGHUP SIGTERM SIGPIPE; do
        grep -qx "trap -- '' $sig" "$FAKE/traps"
    done
    grep -qx applied "$FAKE/screens"
}

@test "rollback_booted: asks, then rolls back to the booted snapshot" {
    touch "$FAKE/booted"
    run rollback_booted 'root=UUID=30e7e149-cea8-4c50-af97-71b88f62c801 rootflags=subvol=/@/.snapshots/4/snapshot ro' <<< y
    [ "$status" -eq 0 ]
    called '^mount -o ro,subvolid=5 /dev/disk/by-uuid/30e7e149-cea8-4c50-af97-71b88f62c801 '
    [[ $output == *'Snapshot: #4, '*'Roll back to snapshot #4? [y/N] '*'rolled back to snapshot #4, reboot to start it' ]]
    [ -f "$FAKE/top/@/usr/lib/modules/7.3.6-arch1-1/vmlinuz" ]
    [ "$(cat "$ESP/EFI/Linux/arch-linux.efi")" = 'uki 7.3.6-arch1-1' ]
    [ "$(ls "$RUN_DIR")" = arch-recovery-rollback.lock ]
}

@test "rollback_booted: the notifier names the snapshot that the rollback takes from the command line" {
    local cmdline num
    touch "$FAKE/booted"
    PROC_CMDLINE=$FAKE/proc-cmdline
    # shellcheck disable=SC2329 # called by the library
    notify-send() { :; }
    # shellcheck disable=SC2329 # called by the library
    ask_rollback() { printf '%s\n' "$1" > "$FAKE/notified"; }
    while IFS='|' read -r cmdline num; do
        printf '%s\n' "$cmdline" > "$PROC_CMDLINE"
        run_notifier
        [ "$(cat "$FAKE/notified")" = "$num" ]
        run rollback_booted "$cmdline" <<< n
        if [[ -n $num ]]; then
            [[ $output == *"Snapshot: #$num, "*"Roll back to snapshot #$num? [y/N] "*'nothing was changed' ]]
        else
            [ "$output" = "arch-recovery: the booted system is no snapshot of Snapper's root config" ]
        fi
    done << EOF
$(snapshot_cmdline 'quiet rw' 'root=/dev/vda2 rootflags=subvol=/@' /@/.snapshots/4/snapshot)|4
root=/dev/vda2 rootflags=compress=zstd,subvol=@/.snapshots/5/snapshot/,ro|5
root=/dev/vda2 rootflags=subvol=/@ rootflags=subvol=/@/.snapshots/4/snapshot|4
root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot rootflags=subvol=/@|
root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot rootflags=compress=zstd|
root=/dev/vda2 rootflags=subvolid=268|
root=/dev/vda2 rootflags=subvol=/.snapshots/4/snapshot|
root=/dev/vda2 quiet|
EOF
}

@test "rollback_booted: a no or no answer at all changes nothing" {
    local before answer
    touch "$FAKE/booted"
    before=$(manifest)
    for answer in n '' x; do
        run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< "$answer"
        [ "$status" -eq 0 ]
        [[ $output == *"nothing was changed" ]]
    done
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' < /dev/null
    [ "$status" -eq 0 ]
    [ "$(manifest)" = "$before" ]
    [ "$(ls "$RUN_DIR")" = arch-recovery-rollback.lock ]
}

@test "rollback_booted: signals and a terminal that goes away cannot stop the rollback halfway" {
    touch "$FAKE/booted"
    fake_apply
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< y
    local sig
    for sig in SIGINT SIGQUIT SIGTSTP SIGHUP SIGTERM SIGPIPE; do
        grep -qx "trap -- '' $sig" "$FAKE/traps"
    done
}

@test "rollback_booted: logind refuses shutdown and reboot while the rollback runs" {
    touch "$FAKE/booted"
    # shellcheck disable=SC2329 # called by the library
    rollback_apply() {
        if [[ -e $FAKE/inhibited ]]; then
            echo blocked > "$FAKE/apply"
        fi
    }
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< y
    [ "$status" -eq 0 ]
    called '^systemd-inhibit --what=shutdown --mode=block --who=Arch Linux Recovery --why=Rolling back to snapshot #4 '
    [ "$(cat "$FAKE/apply")" = blocked ]
    [ ! -e "$FAKE/inhibited" ]
    # No block for a "no"
    : > "$CALLS"
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< n
    run ! called systemd-inhibit
}

@test "rollback_booted: a terminal that goes away before the answer leaves nothing behind" {
    local before
    touch "$FAKE/booted"
    before=$(manifest)
    run unread rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< y
    [ "$status" -eq 130 ]
    [ "$(manifest)" = "$before" ]
    [ "$(ls "$RUN_DIR")" = arch-recovery-rollback.lock ]
}

@test "rollback_booted: mkinitcpio's errors are shown and asked about" {
    local before
    touch "$FAKE/booted" "$FAKE/mkinitcpio-errors"
    before=$(manifest)
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< $'y\nn'
    [ "$status" -eq 0 ]
    [[ $output == *"==> ERROR: Hook 'plymouth' cannot be found"*'The build reported errors. Roll back anyway? [y/N] '*'nothing was changed' ]]
    [ "$(manifest)" = "$before" ]
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< $'y\ny'
    [ "$status" -eq 0 ]
    [[ $output == *'rolled back to snapshot #4, reboot to start it' ]]
}

@test "rollback_booted: one at a time, a second start is refused" {
    touch "$FAKE/booted"
    rollback_begin /dev/vda2
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot' <<< y
    [ "$status" -eq 1 ]
    [ "$output" = "arch-recovery: another rollback is running" ]
}

@test "rollback_booted: only in a booted snapshot of Snapper's root config, only as root" {
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@/.snapshots/4/snapshot'
    [ "$status" -eq 2 ]
    [ "$output" = "arch-recovery: this is no booted snapshot: roll back from the recovery's menu" ]
    touch "$FAKE/booted"
    run rollback_booted 'root=/dev/vda2 rootflags=subvol=/@'
    [ "$status" -eq 1 ]
    [[ $output == *"the booted system is no snapshot of Snapper's root config" ]]
    run rollback_booted 'rootflags=subvol=/@/.snapshots/4/snapshot'
    [ "$output" = "arch-recovery: the kernel command line names no root device" ]
    [ -z "$(ls "$RUN_DIR")" ]
    # shellcheck disable=SC2016 # expanded by the inner bash
    run setpriv --reuid=65534 --regid=65534 --clear-groups bash -c \
        '. "$1/lib/common.sh"; . "$1/lib/rollback.sh"; rollback_booted ""' _ "$REPO"
    [ "$status" -eq 2 ]
    [ "$output" = "arch-recovery: this needs root" ]
}
