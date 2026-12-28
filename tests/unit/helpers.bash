# Helpers of the unit tests: the library with its paths below the test's
# temporary directory and a fake system that the commands in stubs/ answer
# from $FAKE
# shellcheck shell=bash

bats_require_minimum_version 1.5.0

REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
export FIXTURES=$BATS_TEST_DIRNAME/fixtures

setup_lib() {
    local f
    for f in "$REPO"/lib/*.sh; do
        # shellcheck source=/dev/null
        . "$f"
    done
    export FAKE=$BATS_TEST_TMPDIR/fake CALLS=$BATS_TEST_TMPDIR/calls
    export STATE_DIR=$BATS_TEST_TMPDIR/state
    # shellcheck disable=SC2034 # read by the library
    PKGLIB=$REPO
    SYS_EFI=$FAKE/sys-firmware-efi
    MODULES_DIR=$FAKE/modules
    VCONSOLE_CONF=$FAKE/vconsole.conf
    FSTAB=$FAKE/fstab
    # shellcheck disable=SC2034 # read by the library
    KBD_MODEL_MAP=$FAKE/kbd-model-map
    ESP=$FAKE/esp
    # shellcheck disable=SC2034 # read by the library
    ESP_MOUNT=$ESP
    export TMPDIR=$BATS_TEST_TMPDIR
    mkdir -p "$FAKE"
    : > "$CALLS"
    PATH=$BATS_TEST_DIRNAME/stubs:$PATH
}

# A system of the fixture VM $1 (default ai45-snapper), booted with UEFI and
# kernel 7.3.6-arch1-1, ESP mounted, Secure Boot off. For the checks as
# ai45-snapper: systemd-boot 262.2, Snapper with the config root, the
# subvolumes of archinstall mounted, bootctl
# lists the system's own image as the default entry.
fake_system() {
    local base=$FIXTURES/${1:-ai45-snapper} snapper=$FIXTURES/ai45-snapper
    local -A part
    mkdir -p "$SYS_EFI" "$ESP"
    touch "$FAKE/esp-mounted"
    cp "$FIXTURES/ai45-snapper/uname-r.txt" "$FAKE/uname-r"
    echo btrfs > "$FAKE/root-fstype"
    cp "$base/findmnt-root-P.txt" "$FAKE/findmnt-root"
    cp "$base/lsblk-stack-P.txt" "$FAKE/lsblk-stack"
    cp "$base/lsblk-esp-P.txt" "$FAKE/lsblk-esp"
    echo /dev/vda1 > "$FAKE/esp-source"
    read_pairs "$(cat "$base/lsblk-esp-P.txt")" part
    echo "/dev/${part[PKNAME]} ${part[PARTN]} ${part[PARTUUID]}" > "$FAKE/partitions"
    cp "$base/efibootmgr-v.txt" "$FAKE/nvram"
    cp "$base/etc-vconsole.conf.txt" "$VCONSOLE_CONF"
    cp "$FIXTURES/ai45-snappac-used/etc-fstab.txt" "$FSTAB"
    cp "$FIXTURES/container/lsinitcpio.txt" "$FAKE/lsinitcpio"
    printf '%s\n' '/lib filesystem' '/etc/passwd filesystem' '/usr/bin/bash bash' \
        '/usr/bin/fzf fzf' '/usr/bin/kmscon kmscon' \
        '/usr/lib/systemd/system/initrd.target systemd' \
        '/usr/share/fonts/TTF/DejaVuSansMono.ttf ttf-dejavu' > "$FAKE/owners"
    fake_kernel 7.3.6-arch1-1
    echo '{"installed":false,"guid":"","setup_mode":false,"secure_boot":false,"vendors":[]}' \
        > "$FAKE/sbctl-status"
    fake_sdboot 262.2-1-arch
    cp "$snapper/lsblk-parttypes.txt" "$FAKE/parttypes"
    mkdir -p "$FAKE/mountpoints"
    cp "$snapper/stat-inodes.txt" "$FAKE/stat-inodes"
    cp "$snapper/stat-fstypes.txt" "$FAKE/stat-fstypes"
    # Each Btrfs subvolume has its own device number
    printf '%s\n' '/ 36' '/home 37' '/.snapshots 38' > "$FAKE/stat-devices"
    cp "$snapper/snapper-list-configs.json" "$FAKE/snapper-configs"
    cp "$snapper/bootctl-preview.json" "$FAKE/bootctl-list.json"
}

# The path $1 as part of the root subvolume: the device number of /
fake_in_root() {
    echo "$1 $(awk '$1 == "/" { d = $2 } END { print d }' "$FAKE/stat-devices")" >> "$FAKE/stat-devices"
}

# The fake system booted from its UKI: /etc/kernel/cmdline of
# ai45-snappac-used as the running command line and in the root / at
# $FAKE/root, where root_run runs the commands of the root / (relative paths
# as after chroot)
fake_uki_boot() {
    mkdir -p "$FAKE/root/etc/kernel"
    cp "$FIXTURES/ai45-snappac-used/etc-kernel-cmdline.txt" "$FAKE/root/etc/kernel/cmdline"
    # shellcheck disable=SC2034 # read by the library
    PROC_CMDLINE=$FAKE/proc-cmdline
    cp "$FAKE/root/etc/kernel/cmdline" "$PROC_CMDLINE"
    # shellcheck disable=SC2329 # called by the library
    root_run() {
        [[ $1 == / ]] || return 1
        shift
        (cd "$FAKE/root" && "$@")
    }
}

# systemd-boot of version $1 on the ESP: its EFI binary, which holds the
# version in a marker as systemd-boot's build writes it (twice, between
# binary data). Without $1 a binary without marker.
fake_sdboot() {
    local file=$ESP/EFI/systemd/systemd-bootx64.efi
    mkdir -p "${file%/*}"
    printf 'MZ\x90\0\3\0\0\0\xff\xff\0\0\n' > "$file"
    if [[ -n ${1-} ]]; then
        printf '\0#### LoaderInfo: systemd-boot %s ####\0\x01\xfe' "$1" "$1" >> "$file"
    fi
    printf 'PE\0\0d\x86\n\0' >> "$file"
}

# The EFI variable $1 of systemd-boot set to the entry ID $2, as bootctl
# writes it (set-oneshot, set-preferred, set-default)
fake_loader_var() {
    local id=$2 i
    mkdir -p "$SYS_EFI/efivars"
    {
        printf '\7\0\0\0'
        for (( i = 0; i < ${#id}; i++ )); do
            printf '%s\0' "${id:i:1}"
        done
        printf '\0\0'
    } > "$SYS_EFI/efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
}

# A one-shot boot of the entry $1 pending
fake_oneshot() {
    fake_loader_var LoaderEntryOneShot "$1"
}

# The record of setup in the state directory
fake_set_up() {
    mkdir -p "$STATE_DIR"
    touch "$STATE_DIR/set-up"
}

# sbctl has its keys
fake_sbctl_keys() {
    echo '{"installed":true}' > "$FAKE/sbctl-status"
}

# The firmware's Secure Boot on ($1 is 1) or off (0)
fake_secure_boot() {
    mkdir -p "$SYS_EFI/efivars"
    printf '\6\0\0\0%b' "\\$1" > "$SYS_EFI/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
}

# Kernel $1 installed by the package $2 (default linux)
fake_kernel() {
    mkdir -p "$MODULES_DIR/$1"
    touch "$MODULES_DIR/$1/vmlinuz"
    echo "$MODULES_DIR/$1/vmlinuz ${2:-linux}" >> "$FAKE/owners"
}

# An installed recovery: image, inputs and command line in the state
# directory, the image on the ESP with the addon of an older version
fake_installed() {
    mkdir -p "$STATE_DIR" "$ESP/$ESP_IMAGE.extra.d"
    echo "old image" > "$STATE_DIR/$IMAGE_FILE"
    cp "$STATE_DIR/$IMAGE_FILE" "$ESP/$ESP_IMAGE"
    printf '%s\n' bash filesystem fzf kmscon systemd ttf-dejavu > "$STATE_DIR/inputs"
    recovery_cmdline > "$STATE_DIR/cmdline"
    echo addon > "$ESP/$ESP_IMAGE.extra.d/root.addon.efi"
    : > "$CALLS"
}

# True when a stub was called with arguments matching the ERE $1
called() {
    grep -qE -- "$1" "$CALLS"
}

# A system locale (LANG) that folds I to the dotless i of Turkish: the POSIX
# locale with that change, built below the test's directory. Skips the test
# without the POSIX locale's source.
turkish_locale() {
    local word=EFI src=$BATS_TEST_TMPDIR/tr_TR rc=0
    [[ -r /usr/share/i18n/locales/POSIX ]] || skip "no source of the POSIX locale"
    sed 's/(<U0049>,<U0069>)/(<U0049>,<U0131>)/' /usr/share/i18n/locales/POSIX > "$src"
    export LOCPATH=$BATS_TEST_TMPDIR/locale
    mkdir "$LOCPATH"
    localedef -c -i "$src" -f UTF-8 "$LOCPATH/tr_TR.UTF-8" > /dev/null 2>&1 || rc=$?
    # 1: warnings about the categories that the POSIX locale lacks
    (( rc <= 1 ))
    unset -v LC_ALL LC_CTYPE
    export LANG=tr_TR.UTF-8
    [ "${word,,}" = "$(printf 'ef\xc4\xb1')" ]
}
