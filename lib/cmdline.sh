# Kernel command line of the recovery, built into its image. The bootstrap
# reads it. So does the rollback in a booted snapshot, which gets the
# recovery's root=.
# shellcheck shell=bash

# quiet, then root=, rootflags= (Btrfs), the LUKS device and the keymap of
# this system
recovery_cmdline() {
    local line luks keymap cmdline
    local -A root
    line=$(findmnt -nvP -o SOURCE,UUID,FSTYPE,FSROOT /) || return 1
    read_pairs "$line" root
    if [[ -n ${root[UUID]-} ]]; then
        cmdline="root=UUID=${root[UUID]}"
    elif [[ ${root[SOURCE]-} == /dev/* ]]; then
        cmdline="root=${root[SOURCE]}"
    else
        return 1
    fi
    if [[ ${root[FSTYPE]-} == btrfs ]]; then
        cmdline+=" rootflags=subvol=${root[FSROOT]-}"
    fi
    if luks=$(luks_cmdline "${root[SOURCE]-}"); then
        cmdline+=" $luks"
    fi
    if keymap=$(env_value "$VCONSOLE_CONF" KEYMAP) && [[ -n $keymap ]]; then
        cmdline+=" vconsole.keymap=$keymap"
    fi
    printf 'quiet %s\n' "$cmdline"
}

# cryptdevice= and rd.luks.name= for the LUKS device under the device $1:
# the first crypt mapping on the way down and the LUKS partition below it
luks_cmdline() {
    local line name=
    local -A dev
    [[ -n $1 ]] || return 1
    while IFS= read -r line; do
        read_pairs "$line" dev
        if [[ -z $name ]]; then
            [[ ${dev[TYPE]-} != crypt ]] || name=${dev[NAME]-}
        elif [[ ${dev[FSTYPE]-} == crypto_LUKS && -n ${dev[UUID]-} ]]; then
            printf 'cryptdevice=UUID=%s:%s rd.luks.name=%s=%s\n' \
                "${dev[UUID]}" "$name" "${dev[UUID]}" "$name"
            return 0
        fi
    done < <(lsblk -nsP -o NAME,TYPE,FSTYPE,UUID "$1" 2>/dev/null)
    return 1
}

# The value of the last parameter $2= on the kernel command line $1. Fails
# without one.
cmdline_value() {
    local word value found=
    local -a words
    read -ra words <<< "$1"
    for word in "${words[@]}"; do
        if [[ $word == "$2="* ]]; then
            value=${word#"$2="}
            found=1
        fi
    done
    [[ -n $found ]] || return 1
    printf '%s\n' "$value"
}

# The device of the root= value $1 in the forms recovery_cmdline writes:
# UUID= as udev links it or a path below /dev
root_device() {
    case $1 in
        UUID=?*) printf '/dev/disk/by-uuid/%s\n' "${1#UUID=}" ;;
        /dev/?*) printf '%s\n' "$1" ;;
        *) return 1 ;;
    esac
}
