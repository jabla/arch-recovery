# The ESP: where it is, copying the image and its addon there, removing them.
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

# Remove the image and its addons from the ESP at $1
esp_remove() {
    rm -f -- "$1/$ESP_IMAGE" "$1/$ESP_IMAGE.new" &&
        rm -rf -- "$1/$ESP_IMAGE.extra.d"
}

# The partition UUID of the ESP that the machine booted from, in lower case:
# systemd-boot and systemd-stub set it in the EFI variable
# LoaderDevicePartUUID, as UTF-16 after 4 bytes of attributes. Fails
# without it.
loader_partuuid() {
    local uuid
    uuid=$(tail -c +5 -- "$SYS_EFI/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f" \
        2>/dev/null | tr -d '\0')
    [[ $uuid =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]] || return 1
    printf '%s\n' "${uuid,,}"
}
