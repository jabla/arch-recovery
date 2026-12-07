#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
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

@test "sign_if_wanted: fails when sbctl cannot sign" {
    echo '{"installed":true,"setup_mode":false,"secure_boot":true}' > "$FAKE/sbctl-status"
    run ! sign_if_wanted "$FAKE/missing-dir/x.efi"
}
