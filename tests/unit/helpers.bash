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
    # shellcheck disable=SC2034 # read by the library
    KBD_MODEL_MAP=$FAKE/kbd-model-map
    ESP=$FAKE/esp
    mkdir -p "$FAKE"
    : > "$CALLS"
    PATH=$BATS_TEST_DIRNAME/stubs:$PATH
}

# A system of the fixture VM $1 (default ai45-snapper), booted with UEFI and
# kernel 7.3.6-arch1-1, ESP mounted, Secure Boot off
fake_system() {
    local base=$FIXTURES/${1:-ai45-snapper}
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
    cp "$FIXTURES/container/lsinitcpio.txt" "$FAKE/lsinitcpio"
    printf '%s\n' '/lib filesystem' '/etc/passwd filesystem' '/usr/bin/bash bash' \
        '/usr/bin/fzf fzf' '/usr/bin/kmscon kmscon' \
        '/usr/lib/systemd/system/initrd.target systemd' \
        '/usr/share/fonts/TTF/DejaVuSansMono.ttf ttf-dejavu' > "$FAKE/owners"
    fake_kernel 7.3.6-arch1-1
    echo '{"installed":false,"guid":"","setup_mode":false,"secure_boot":false,"vendors":[]}' \
        > "$FAKE/sbctl-status"
}

# Kernel $1 installed by the package $2 (default linux)
fake_kernel() {
    mkdir -p "$MODULES_DIR/$1"
    touch "$MODULES_DIR/$1/vmlinuz"
    echo "$MODULES_DIR/$1/vmlinuz ${2:-linux}" >> "$FAKE/owners"
}

# An installed recovery: image, inputs and addon command line in the state
# directory, image and addon on the ESP
fake_installed() {
    mkdir -p "$STATE_DIR" "$ESP/$ESP_IMAGE.extra.d"
    echo "old image" > "$STATE_DIR/$IMAGE_FILE"
    cp "$STATE_DIR/$IMAGE_FILE" "$ESP/$ESP_IMAGE"
    printf '%s\n' bash filesystem fzf kmscon systemd ttf-dejavu > "$STATE_DIR/inputs"
    recovery_cmdline > "$STATE_DIR/cmdline"
    echo "addon: $(cat "$STATE_DIR/cmdline")" > "$ESP/$ESP_ADDON"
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
