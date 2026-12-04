#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
    # The only way into fake_chroot
    # shellcheck disable=SC2329 # called by the library
    root_run() { fake_chroot "$@"; }
}

# chroot into a directory with its own sbctl, logged as chroot: the stub
# answers from the directory, paths in the command are taken inside it. A
# directory without the file sbctl-status has no sbctl.
fake_chroot() {
    local root=$1 arg
    local -a args=()
    shift
    echo "chroot $root $*" >> "$CALLS"
    if [[ ! -f $root/sbctl-status ]]; then
        echo "chroot: failed to run command '$1': No such file or directory" >&2
        return 127
    fi
    for arg; do
        [[ $arg != /* ]] || arg=$root$arg
        args+=("$arg")
    done
    FAKE=$root "${args[@]}"
}

@test "sbctl_status_wants_signing: keys, Secure Boot on, out of setup mode" {
    sbctl_status_wants_signing '{"installed":true,"guid":"x","setup_mode":false,"secure_boot":true,"vendors":["microsoft"]}'
    sbctl_status_wants_signing '{
  "installed": true,
  "setup_mode": false,
  "secure_boot": true
}'
}

@test "sbctl_status_wants_signing: not with Secure Boot off, in setup mode or without keys" {
    run ! sbctl_status_wants_signing '{"installed":true,"setup_mode":false,"secure_boot":false}'
    run ! sbctl_status_wants_signing '{"installed":true,"setup_mode":true,"secure_boot":true}'
    run ! sbctl_status_wants_signing '{"installed":false,"setup_mode":false,"secure_boot":true}'
}

@test "sign_if_wanted: signs with Secure Boot on" {
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/sbctl-status"
    echo image > "$FAKE/x.efi"
    sign_if_wanted "$FAKE/x.efi"
    [ "$(tail -n1 "$FAKE/x.efi")" = signed ]
}

@test "sign_if_wanted: leaves the file alone with Secure Boot off" {
    echo image > "$FAKE/x.efi"
    sign_if_wanted "$FAKE/x.efi"
    [ "$(cat "$FAKE/x.efi")" = image ]
    run ! called 'sbctl sign'
}

@test "sign_if_wanted: the sbctl and keys of the system at a root directory, with chroot" {
    mkdir -p "$FAKE/tree/boot"
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/tree/sbctl-status"
    echo image > "$FAKE/tree/boot/x.efi"
    # This system's sbctl (Secure Boot off) would not sign
    sign_if_wanted /boot/x.efi "$FAKE/tree"
    [ "$(tail -n1 "$FAKE/tree/boot/x.efi")" = signed ]
    called "^chroot $FAKE/tree sbctl status --json\$"
    called "^chroot $FAKE/tree sbctl sign /boot/x.efi\$"
}

@test "signing_wanted: not when the root has no sbctl" {
    mkdir -p "$FAKE/tree"
    run ! signing_wanted "$FAKE/tree"
    called "^chroot $FAKE/tree sbctl status --json\$"
}

@test "sign_if_wanted: fails when sbctl cannot sign" {
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/sbctl-status"
    run ! sign_if_wanted "$FAKE/missing-dir/x.efi"
}
