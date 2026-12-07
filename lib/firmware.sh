# The firmware boot entry of the image (efibootmgr), for when systemd-boot
# itself does not start.
# shellcheck shell=bash

# Path of the image as the firmware loads it
fw_loader() {
    local path=${ESP_IMAGE//\//\\}
    printf '\\%s\n' "$path"
}

# Disk, partition number and partition UUID of the ESP mounted at $1, as
# "<disk> <number> <uuid>". vfat only: without an fstab entry
# systemd-gpt-auto-generator puts an automount on the same mount point.
esp_partition() {
    local source line
    local -A part
    source=$(findmnt -nvo SOURCE -t vfat --mountpoint "$1") || return 1
    line=$(lsblk -ndP -o PKNAME,PARTN,PARTUUID "$source") || return 1
    read_pairs "$line" part
    [[ -n ${part[PKNAME]-} && -n ${part[PARTN]-} && -n ${part[PARTUUID]-} ]] || return 1
    printf '%s %s %s\n' "${part[PKNAME]}" "${part[PARTN]}" "${part[PARTUUID]}"
}

# True when the fields of an HD() device path node, partition number $1,
# table type $2 (gpt, mbr) and signature $3, name the partition with the
# PARTUUID $4 (MBR: <disk signature>-<partition number>, in hex)
hd_is_partition() {
    local num=$1 type=$2 sig=$3 partuuid=$4 disk
    case $type in
        gpt)
            [[ $sig == "$partuuid" ]]
            ;;
        mbr)
            [[ $sig =~ ^0x([0-9a-f]{1,8})$ ]] || return 1
            disk=${BASH_REMATCH[1]}
            [[ $partuuid =~ ^([0-9a-f]{8})-([0-9a-f]{2})$ ]] || return 1
            (( 16#$disk == 16#${BASH_REMATCH[1]} && num == 16#${BASH_REMATCH[2]} ))
            ;;
        *)
            return 1
            ;;
    esac
}

# Boot numbers of the entries in the output of efibootmgr -v on stdin that
# load $2 from the partition with the PARTUUID $1. Paths on the ESP (FAT) and
# the hex digits compare without case, folded as in the C locale. Some
# firmware stores the full device path, with the nodes of the disk's
# controller before the HD() node.
find_entries() {
    local LC_ALL=C
    local partuuid=${1,,} loader=${2,,} line i dev data len path
    local -a nums=() devs=() datas=()
    local re_entry=$'^boot([0-9a-f]{4})[* ] [^\t]*\t(.*)$'
    local re_hd='(^|/)hd\(([0-9]+),(gpt|mbr),([^,]+),[^)]*\)/(.*)$'
    while IFS= read -r line; do
        line=${line,,}
        if [[ $line =~ $re_entry ]]; then
            nums+=("${BASH_REMATCH[1]^^}") devs+=("${BASH_REMATCH[2]}") datas+=('')
        elif (( ${#nums[@]} )) && [[ $line =~ ^\ +data:\ (.+)$ ]]; then
            datas[-1]=${BASH_REMATCH[1]}
        fi
    done
    for i in "${!nums[@]}"; do
        dev=${devs[i]} data=${datas[i]}
        # The optional data follows the path: 16 bytes as a GUID "{...}",
        # bytes 0x20-0x7f as text, others in hex
        if [[ -n $data ]]; then
            len=$(( (${#data} + 1) / 3 ))
            if (( len == 16 )); then
                dev=${dev%'{'*}
            else
                [[ $data =~ ^([2-7][0-9a-f]( |$))+$ ]] || len=$(( len * 2 ))
                (( len < ${#dev} )) || continue
                dev=${dev:0:${#dev}-len}
            fi
        fi
        [[ $dev =~ $re_hd ]] || continue
        path=${BASH_REMATCH[5]}
        [[ $path == "$loader" || $path == "file($loader)" ]] || continue
        if hd_is_partition "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}" "$partuuid"; then
            printf '%s\n' "${nums[i]}"
        fi
    done
}

# Add the entry for the image on the ESP at $1 at the end of BootOrder,
# unless it is there. An existing entry that BootOrder lacks is appended to
# it: firmware boot menus may list only the entries in BootOrder.
ensure_firmware_entry() {
    local disk partn partuuid list loader num order
    local -a nums
    loader=$(fw_loader)
    read -r disk partn partuuid < <(esp_partition "$1") || return 1
    list=$(efibootmgr -v) || return 1
    mapfile -t nums < <(find_entries "$partuuid" "$loader" <<< "$list")
    if (( ${#nums[@]} == 0 )); then
        efibootmgr -q --create-only --disk "/dev/$disk" --part "$partn" --loader "$loader" \
            --label "$LABEL" || return 1
        list=$(efibootmgr -v) || return 1
        mapfile -t nums < <(find_entries "$partuuid" "$loader" <<< "$list")
        (( ${#nums[@]} == 1 )) || return 1
    fi
    order=$(sed -n 's/^BootOrder: //p' <<< "$list")
    for num in "${nums[@]}"; do
        [[ ,${order^^}, != *",$num,"* ]] || return 0
    done
    efibootmgr -q --bootorder "${order:+$order,}${nums[0]}"
}

# Boot numbers of the entries of the image on the ESP at $1, one per line
firmware_entries() {
    local disk partn partuuid list
    read -r disk partn partuuid < <(esp_partition "$1") || return 1
    list=$(efibootmgr -v) || return 1
    find_entries "$partuuid" "$(fw_loader)" <<< "$list"
}

# Delete the entries of the image on the ESP at $1
remove_firmware_entries() {
    local nums num rc=0
    nums=$(firmware_entries "$1") || return 1
    for num in $nums; do
        efibootmgr -q --bootnum "$num" --delete-bootnum || rc=1
    done
    return "$rc"
}
