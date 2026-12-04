#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
}

@test "find_esp: bootctl's ESP, fstab is not read (archinstall writes fstab later)" {
    [ "$(find_esp)" = "$ESP" ]
    called '^bootctl --print-esp-path$'
}

@test "find_esp: fails when no ESP is mounted" {
    rm "$FAKE/esp-mounted"
    run ! find_esp
}

@test "esp_copy: copies a new file and leaves no temporary file" {
    echo new > "$FAKE/src"
    esp_copy "$FAKE/src" "$ESP/EFI/Linux/x.efi"
    [ "$(cat "$ESP/EFI/Linux/x.efi")" = new ]
    [ ! -e "$ESP/EFI/Linux/x.efi.new" ]
}

@test "esp_copy: a failed copy keeps the previous file" {
    mkdir -p "$ESP/EFI/Linux" "$FAKE/bin"
    echo old > "$ESP/EFI/Linux/x.efi"
    echo new > "$FAKE/src"
    # cp writes half of the file, then fails (ESP full)
    # shellcheck disable=SC2016
    printf '#!/bin/bash\necho ne > "${@: -1}"\nexit 1\n' > "$FAKE/bin/cp"
    chmod +x "$FAKE/bin/cp"
    PATH=$FAKE/bin:$PATH run ! esp_copy "$FAKE/src" "$ESP/EFI/Linux/x.efi"
    [ "$(cat "$ESP/EFI/Linux/x.efi")" = old ]
    [ ! -e "$ESP/EFI/Linux/x.efi.new" ]
}

@test "esp_copy: an identical file is not written again" {
    mkdir -p "$ESP/EFI/Linux"
    echo same > "$FAKE/src"
    echo same > "$ESP/EFI/Linux/x.efi"
    touch -d 2020-01-01 "$ESP/EFI/Linux/x.efi"
    esp_copy "$FAKE/src" "$ESP/EFI/Linux/x.efi"
    [ "$(stat -c %Y "$ESP/EFI/Linux/x.efi")" = "$(date -d 2020-01-01 +%s)" ]
}

@test "esp_remove: the image, a leftover temporary file and all addons" {
    mkdir -p "$ESP/$ESP_IMAGE.extra.d" "$ESP/EFI/Linux"
    touch "$ESP/$ESP_IMAGE" "$ESP/$ESP_IMAGE.new" "$ESP/$ESP_ADDON" \
        "$ESP/$ESP_IMAGE.extra.d/console.addon.efi" "$ESP/EFI/Linux/arch-linux.efi"
    esp_remove "$ESP"
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$ESP/$ESP_IMAGE.new" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d" ]
    [ -e "$ESP/EFI/Linux/arch-linux.efi" ]
}

@test "loader_partuuid: the ESP that systemd-boot started from, in lower case" {
    local var=$SYS_EFI/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
    run ! loader_partuuid
    mkdir -p "$SYS_EFI/efivars"
    cp "$FIXTURES/ai45-snapper/efivar-LoaderDevicePartUUID.bin" "$var"
    [ "$(loader_partuuid)" = a329698d-7f43-42b6-b6cd-86cfaf5b1f50 ]
    printf '\6\0\0\0x\0' > "$var"
    run ! loader_partuuid
}
