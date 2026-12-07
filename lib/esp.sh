# The ESP: where it is, copying the image there, removing it.
# shellcheck shell=bash

# Mount point of the ESP. bootctl finds it also without an fstab entry
# (archinstall installs packages before it writes fstab).
find_esp() {
    local esp
    esp=$(bootctl --print-esp-path 2>/dev/null) && [[ -d $esp ]] || return 1
    printf '%s\n' "$esp"
}

# Copy $1 to $2 on the ESP through $2.new, so that a crash never leaves an
# incomplete $2 behind. The previous file stays when the copy fails.
esp_copy() {
    local src=$1 dest=$2
    cmp -s -- "$src" "$dest" && return 0
    if mkdir -p -- "${dest%/*}" && cp -- "$src" "$dest.new" && sync -- "$dest.new" &&
        mv -f -- "$dest.new" "$dest"; then
        return 0
    fi
    rm -f -- "$dest.new"
    return 1
}

# Remove the image and the addon of an older version from the ESP at $1.
# Fails when the image stays.
esp_remove() {
    esp_remove_addon "$1"
    rm -f -- "$1/$ESP_IMAGE" "$1/$ESP_IMAGE.new"
}

# Remove the addon of an older version from the ESP at $1, then its
# directory when it is empty: other addons are the user's
esp_remove_addon() {
    rm -f -- "$1/$ESP_IMAGE.extra.d/root.addon.efi"
    rmdir -- "$1/$ESP_IMAGE.extra.d" 2>/dev/null || :
}

# The value of the EFI variable $1 of systemd-boot and systemd-stub: ASCII
# text, stored as UTF-16 after 4 bytes of attributes. Fails when it is not
# set.
loader_var() {
    local value
    value=$(tail -c +5 -- "$SYS_EFI/efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f" 2>/dev/null |
        tr -d '\0')
    [[ -n $value ]] || return 1
    printf '%s\n' "$value"
}

# True while a one-shot boot is pending (bootctl set-oneshot, systemctl
# reboot --boot-loader-entry): the next boot starts that entry
oneshot_pending() {
    loader_var LoaderEntryOneShot >/dev/null
}

# Read the /boot line of the fstab $1 into the associative array named $2:
# SOURCE, FSTYPE and OPTIONS. True when it is an ESP (vfat).
fstab_esp() {
    local line
    local -n esp_=$2
    line=$(findmnt --fstab --tab-file "$1" -nP -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot 2>/dev/null)
    read_pairs "$line" esp_
    [[ ${esp_[FSTYPE]-} == vfat ]]
}
