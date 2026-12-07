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

# True when the output of "sbctl status --json" ($1) says that sbctl has
# its keys, Secure Boot is on and the firmware is out of setup mode
sbctl_status_wants_signing() {
    local s='[[:space:]]*'
    [[ $1 =~ \"installed\"$s:${s}true ]] &&
        [[ $1 =~ \"secure_boot\"$s:${s}true ]] &&
        [[ $1 =~ \"setup_mode\"$s:${s}false ]]
}

# True when sbctl wants the recovery signed
signing_wanted() {
    local status
    status=$(sbctl status --json 2>/dev/null) || return 1
    sbctl_status_wants_signing "$status"
}

# Sign the file $1 when Secure Boot needs it
sign_if_wanted() {
    signing_wanted || return 0
    sbctl sign "$1" >/dev/null
}
