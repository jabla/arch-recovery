#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
    echo image > "$FAKE/x.efi"
}

# The image as it was, no signed copy beside it
unsigned() {
    [ "$(cat "$FAKE/x.efi")" = image ]
    [ -z "$(find "$FAKE" -name 'x.efi?*')" ]
}

@test "sign_if_wanted: signs with sbctl's keys, whatever the firmware's state" {
    local state
    # Secure Boot on, off, the firmware in setup mode
    for state in '"setup_mode":false,"secure_boot":true' '"setup_mode":false,"secure_boot":false' \
        '"setup_mode":true,"secure_boot":false'; do
        echo image > "$FAKE/x.efi"
        echo "{\"installed\":true,\"guid\":\"x\",$state,\"vendors\":[]}" > "$FAKE/sbctl-status"
        sign_if_wanted "$FAKE/x.efi"
        [ "$(cat "$FAKE/x.efi")" = "$(printf 'image\nsigned')" ]
        [ -z "$(find "$FAKE" -name 'x.efi?*')" ]
    done
}

@test "sign_if_wanted: shows what sbctl prints, it may ask for a Yubikey" {
    fake_sbctl_keys
    run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 0 ]
    [ "$output" = "Signed $FAKE/x.efi.signed" ]
}

@test "sign_if_wanted: leaves the image alone without keys" {
    run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    unsigned
    run ! called 'sbctl sign'
}

@test "sign_if_wanted: leaves the image alone without sbctl" {
    mkdir "$FAKE/bin"
    ln -s "$(type -P jq)" "$FAKE/bin/jq"
    PATH=$FAKE/bin run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    unsigned
}

@test "sign_if_wanted: a failed signature is a warning with Secure Boot off" {
    fake_sbctl_keys
    touch "$FAKE/sbctl-sign-fails"
    run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 0 ]
    [ "$output" = "arch-recovery: warning: sbctl did not sign the recovery: run sudo arch-recovery rebuild before turning Secure Boot on" ]
    unsigned
}

@test "sign_if_wanted: a failed signature is an error with Secure Boot on" {
    fake_sbctl_keys
    fake_secure_boot 1
    touch "$FAKE/sbctl-sign-fails"
    run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 1 ]
    unsigned
}

# As with a broken /etc/sbctl/sbctl.conf
@test "sign_if_wanted: a failing sbctl status is a warning with Secure Boot off" {
    rm "$FAKE/sbctl-status"
    run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 0 ]
    [[ $output == *"arch-recovery: warning: sbctl did not sign the recovery"* ]]
    unsigned
}

@test "sign_if_wanted: a failing sbctl status is an error with Secure Boot on" {
    rm "$FAKE/sbctl-status"
    fake_secure_boot 1
    run sign_if_wanted "$FAKE/x.efi"
    [ "$status" -eq 1 ]
    unsigned
}
