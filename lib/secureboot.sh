# Secure Boot: sbctl signs the image, its addon and the boot files that a
# rollback installs.
# shellcheck shell=bash

# True when the output of "sbctl status --json" ($1) says that sbctl has
# its keys, Secure Boot is on and the firmware is out of setup mode
sbctl_status_wants_signing() {
    local s='[[:space:]]*'
    [[ $1 =~ \"installed\"$s:${s}true ]] &&
        [[ $1 =~ \"secure_boot\"$s:${s}true ]] &&
        [[ $1 =~ \"setup_mode\"$s:${s}false ]]
}

# sbctl of the system with the root directory $1: this system's for /, else
# the one installed in $1, with its keys
sbctl_in() {
    local root=$1
    shift
    if [[ $root == / ]]; then
        sbctl "$@"
    else
        root_run "$root" sbctl "$@"
    fi
}

# True when the sbctl of the system at $1 (default /) wants its files signed
signing_wanted() {
    local status
    status=$(sbctl_in "${1:-/}" status --json 2>/dev/null) || return 1
    sbctl_status_wants_signing "$status"
}

# Sign the file $1, a path in the system at $2 (default /), when Secure Boot
# needs it
sign_if_wanted() {
    signing_wanted "${2:-/}" || return 0
    sbctl_in "${2:-/}" sign "$1" >/dev/null
}
