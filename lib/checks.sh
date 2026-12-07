# The checks of setup, check, rebuild and the pacman hook: what this system
# needs for the recovery. Each check prints one line: ok, failed with its fix
# or a warning.
# shellcheck shell=bash

# The requirements in the README, named by the checks of the ESP, / and /home
README_REQUIREMENTS=https://github.com/jabla/arch-recovery#requirements
# systemd-boot before 260 ignores "preferred" in loader.conf and the EFI
# variable LoaderEntryPreferred, which bootctl counts when it lists the
# default entry
SDBOOT_MIN=260
# The partition type of XBOOTLDR, which systemd mounts at /boot in place of
# the ESP
XBOOTLDR_TYPE=bc13c2ff-59e6-4262-a352-b275fd6f7172

# The lines of the results. With CHECKS_QUIET set only failures and
# warnings.
check_ok() {
    [[ -n ${CHECKS_QUIET-} ]] || msg "ok: $*"
}

check_skipped() {
    [[ -n ${CHECKS_QUIET-} ]] || msg "skipped: $*"
}

check_failed() {
    err "failed: $*"
    return 1
}

check_warn() {
    err "warning: $*"
}

# True when $1 is not part of the root subvolume: its device number is not
# that of /. Each file system and each Btrfs subvolume has its own, which
# its directories share. Snapshots of the root subvolume and a rollback
# leave $1 out then. A missing $1 counts as part of it.
outside_root() {
    local dev root
    dev=$(stat -L -c %d -- "$1" 2>/dev/null) && root=$(stat -L -c %d -- /) && [[ $dev != "$root" ]]
}

# Booted with UEFI
check_boot() {
    if ! is_uefi; then
        check_failed "not booted with UEFI"
    else
        check_ok "booted with UEFI"
    fi
}

# The ESP is a vfat partition mounted at /boot with a line in /etc/fstab.
# Its disk has no XBOOTLDR partition.
check_esp() {
    local esp disk types
    # shellcheck disable=SC2034 # filled by fstab_esp
    local -A fs
    local need="arch-recovery needs the ESP at $ESP_MOUNT and no XBOOTLDR partition, see $README_REQUIREMENTS"
    if ! esp=$(find_esp); then
        check_failed "no ESP is mounted: $need"
    elif [[ $esp != "$ESP_MOUNT" ]]; then
        check_failed "the ESP is mounted at $esp: $need"
    elif ! read -r disk _ < <(esp_partition "$esp") ||
        ! types=$(lsblk -nro NAME,PARTTYPE -- "/dev/$disk"); then
        check_failed "the partitions of the ESP's disk cannot be read"
    elif grep -qiwF -- "$XBOOTLDR_TYPE" <<< "$types"; then
        check_failed "the disk /dev/$disk has an XBOOTLDR partition: $need"
    elif ! fstab_esp "$FSTAB" fs; then
        check_failed "$FSTAB mounts no ESP (vfat) at $ESP_MOUNT: a rollback mounts the ESP with this line," \
            "see $README_REQUIREMENTS"
    else
        check_ok "the ESP is mounted at $esp"
    fi
}

# The version of systemd-boot in the EFI binary $1, from the marker that
# bootctl reads too: "#### LoaderInfo: systemd-boot <version> ####". Fails
# without one.
sdboot_version() {
    local marker
    marker=$(LC_ALL=C grep -ao '#### LoaderInfo: systemd-boot [0-9][[:graph:]]* ####' -- "$1" \
        2>/dev/null) || return 1
    marker=${marker%%$'\n'*}
    marker=${marker#'#### LoaderInfo: systemd-boot '}
    printf '%s\n' "${marker%' ####'}"
}

# systemd-boot 260 or newer is installed on the ESP. The version is read from
# its file, so it counts right after "bootctl update", before a reboot.
check_sdboot() {
    local esp file version
    if ! bootctl is-installed >/dev/null 2>&1 || ! esp=$(find_esp); then
        check_failed "systemd-boot is not installed on the ESP: arch-recovery needs it as the boot loader"
        return
    fi
    file=$esp/EFI/systemd/systemd-bootx64.efi
    if ! version=$(sdboot_version "$file"); then
        check_failed "$file has no version of systemd-boot: arch-recovery needs systemd-boot" \
            "$SDBOOT_MIN or newer"
    elif (( ${version%%[!0-9]*} < SDBOOT_MIN )); then
        check_failed "systemd-boot $version on the ESP is older than $SDBOOT_MIN: run sudo bootctl update"
    else
        check_ok "systemd-boot $version is on the ESP"
    fi
}

# / is a Btrfs subvolume below the top level: a rollback replaces it
check_root() {
    local line
    local -A root=()
    line=$(findmnt -nvP -o SOURCE,UUID,FSTYPE,FSROOT /) && read_pairs "$line" root
    if [[ ${root[FSTYPE]-} != btrfs ]]; then
        check_failed "/ is not on Btrfs: arch-recovery needs / in a Btrfs subvolume, see" \
            "$README_REQUIREMENTS"
    elif [[ ${root[FSROOT]-/} == / ]]; then
        check_failed "/ is the top level of its Btrfs file system: arch-recovery needs / in a" \
            "subvolume, see $README_REQUIREMENTS"
    else
        check_ok "/ is the Btrfs subvolume ${root[FSROOT]}"
    fi
}

# /home is not part of the root subvolume: a rollback leaves it as it is
check_home() {
    if outside_root /home; then
        check_ok "/home is not part of the root subvolume"
    else
        check_failed "/home is part of the root subvolume: arch-recovery needs /home in its own" \
            "subvolume or file system, see $README_REQUIREMENTS"
    fi
}

# Snapper's config root for / keeps its snapshots in /.snapshots, a
# subvolume nested in the root subvolume, where the recovery finds them
check_snapper() {
    local out line rc=0
    local -A mnt=()
    local create='run sudo snapper -c root create-config / and sudo systemctl enable --now'
    local need='arch-recovery needs the subvolume that snapper -c root create-config / makes'
    create+=' snapper-timeline.timer snapper-cleanup.timer'
    out=$(snapper --no-dbus --jsonout list-configs 2>/dev/null) || rc=$?
    if (( rc == 127 )); then
        check_failed "Snapper is not installed: install snapper, then $create"
    elif ! jq -e 'any(.configs[]?; .config == "root" and .subvolume == "/")' <<< "$out" \
        >/dev/null 2>&1; then
        check_failed "Snapper has no config root for /: $create"
    elif line=$(findmnt -nvP -o SOURCE,FSTYPE,FSROOT --mountpoint /.snapshots); then
        read_pairs "$line" mnt
        check_failed "/.snapshots is its own mount of ${mnt[FSROOT]-}, which is not supported: $need"
    elif ! is_subvolume /.snapshots; then
        check_failed "/.snapshots is not a Btrfs subvolume: $need"
    else
        check_ok "Snapper's config root keeps its snapshots in /.snapshots"
    fi
}

# systemd-boot does not start the recovery by default: bootctl lists the
# entries of the ESP with the default that systemd-boot 260 and newer choose
check_default() {
    local out res recovery booted fix='' conf=$ESP_MOUNT/loader/loader.conf
    # The recovery (none, listed or default) and the booted entry, separated
    # by a tab
    if ! out=$(bootctl --esp-path="$ESP_MOUNT" list --json=short --no-pager 2>/dev/null) ||
        ! res=$(jq -er --arg img "$IMAGE_FILE" 'map(select(.id == $img)) as $rec
            | map(select(.id != $img)) as $oth
            | [ (if $rec == [] then "none" elif any($rec[]; .isDefault == true) then "default"
                 else "listed" end),
                (first($oth[] | select(.isSelected == true and (.id | type) == "string") | .id) // "")
              ] | @tsv' <<< "$out" 2>/dev/null); then
        check_failed "the default boot entry cannot be checked: see sudo bootctl list"
        return 1
    fi
    IFS=$'\t' read -r recovery booted <<< "$res"
    if [[ $recovery == none ]]; then
        check_failed "bootctl lists no recovery entry, so the default boot entry cannot be checked:" \
            "run sudo arch-recovery rebuild"
        return 1
    fi
    if [[ $recovery == default ]]; then
        # The EFI variables of bootctl set-preferred and set-default, which
        # the boot menu sets too, come before loader.conf
        ! loader_var LoaderEntryPreferred >/dev/null || fix="sudo bootctl set-preferred ''"
        ! loader_var LoaderEntryDefault >/dev/null || fix+="${fix:+ and }sudo bootctl set-default ''"
        if [[ -n $fix ]]; then
            fix="run $fix"
        elif [[ -n $booted ]]; then
            fix="use the line \"default $booted\" in $conf"
        else
            fix="add a line \"default <ID>\" to $conf, with the ID of this system's entry from bootctl list"
        fi
        check_failed "systemd-boot would start the recovery by default: $fix"
        return 1
    fi
    check_ok "systemd-boot does not start the recovery by default"
}

# The running kernel is installed: the build takes it
check_kernel() {
    local kver
    kver=$(uname -r)
    if kernel_installed "$kver"; then
        check_ok "the running kernel $kver is installed"
    else
        check_failed "the running kernel $kver is not installed: reboot first, then run setup again"
    fi
}

# Warn when a snapshot started from the recovery would boot without some
# parameters of the running command line. That boot takes the parameters of
# the snapshot's files, else the running command line, which is then the
# recovery's own. Not compared: what the snapshot boot sets itself (see
# snapshot_cmdline) and the boot loader's initrd=.
warn_snapshot_params() {
    local params param
    local -a running missing=()
    params=$(uki_params /) || params=$(recovery_cmdline)
    params=" ${params//[[:space:]]/ } "
    read -ra running < "$PROC_CMDLINE"
    for param in "${running[@]}"; do
        case $param in
            root=* | rootflags=* | rw | ro | resume=* | resume_offset=* | initrd=*) ;;
            cryptdevice=* | rd.luks=* | rd.luks.* | luks=* | luks.*) ;;
            *) [[ $params == *" $param "* ]] || missing+=("$param") ;;
        esac
    done
    if (( ${#missing[@]} == 0 )); then
        check_ok "a snapshot started from the recovery boots with the kernel parameters of the" \
            "running system"
    else
        check_warn "a snapshot started from the recovery boots without the kernel parameters" \
            "${missing[*]}: add them to /etc/kernel/cmdline, snapshots taken after that keep them"
    fi
}

# While a one-shot boot is pending, bootctl lists the entry it starts as the
# default. The hook skips the default entry then, the commands fail ($1 as
# for run_checks).
check_oneshot() {
    [[ $1 == hook ]] || check_failed "a one-shot boot is pending: reboot first or clear it with" \
        "sudo bootctl set-oneshot ''"
}

# The checks of this system, one line each. $1 says which and how:
#   all    setup and check: every check, ok lines and warnings too
#   build  rebuild: the hard checks, failures only
#   hook   the pacman hook: the hard checks without the running kernel,
#          failures only
# With $2 install the image on the ESP is replaced next: its default entry
# is checked after the install (check_installed), so that the new image
# replaces one that bootctl does not list. Returns 0 when the hard checks
# pass, else 1. The default entry needs the ESP, systemd-boot and the
# recovery on it.
run_checks() {
    local which=$1 install=${2-} rc=0 esp_ok=1
    local CHECKS_QUIET=
    [[ $which == all ]] || CHECKS_QUIET=1
    check_boot || rc=1
    check_esp || rc=1 esp_ok=
    check_sdboot || rc=1 esp_ok=
    check_root || rc=1
    check_home || rc=1
    check_snapper || rc=1
    if [[ -z $esp_ok ]]; then
        check_skipped "the check of the default boot entry needs the ESP and systemd-boot" \
            "$SDBOOT_MIN or newer"
    elif oneshot_pending; then
        check_oneshot "$which" || rc=1
    elif [[ -z $install && -f $ESP_MOUNT/$ESP_IMAGE ]]; then
        check_default || rc=1
    else
        check_skipped "the default boot entry is checked with the recovery on the ESP"
    fi
    if [[ $which != hook ]]; then
        check_kernel || rc=1
    fi
    if [[ $which == all ]]; then
        warn_snapshot_params
    fi
    return "$rc"
}

# After an install: the default entry of the recovery on the ESP, $1 as for
# run_checks. Nothing to check without the image.
check_installed() {
    local CHECKS_QUIET=
    [[ $1 == all ]] || CHECKS_QUIET=1
    [[ -f $ESP_MOUNT/$ESP_IMAGE ]] || return 0
    if oneshot_pending; then
        check_oneshot "$1"
    else
        check_default
    fi
}
