# Secure Boot: whether it is on, signing the recovery image with sbctl.
# shellcheck shell=bash

# True when Secure Boot is on: the firmware's EFI variable SecureBoot is 1
# after its 4 bytes of attributes (it is 0 in setup mode)
secure_boot_on() {
    local value
    value=$(od -An -tu1 -j4 -N1 -- "$SYS_EFI/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c" \
        2>/dev/null) || return 1
    [[ ${value//[[:space:]]/} == 1 ]]
}

# Sign the image $1 when sbctl has its keys, also before Secure Boot is on.
# sbctl writes in place, a copy keeps $1 whole when it fails. That is an
# error only with Secure Boot on, also when "sbctl status" fails.
sign_if_wanted() {
    local installed
    command -v sbctl >/dev/null || return 0
    installed=$(sbctl status --json | jq .installed)
    [[ $installed != false ]] || return 0
    # The output of sbctl stays visible: it may ask for a Yubikey
    if [[ $installed == true ]] && cp -- "$1" "$1.signed" && sbctl sign "$1.signed" &&
        mv -f -- "$1.signed" "$1"; then
        return 0
    fi
    rm -f -- "$1.signed"
    ! secure_boot_on || return 1
    err "warning: sbctl did not sign the recovery: run sudo arch-recovery rebuild before" \
        "turning Secure Boot on"
}
