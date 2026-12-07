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

@test "esp_remove: the image, a leftover temporary file and the addon of an older version, other addons stay" {
    mkdir -p "$ESP/$ESP_IMAGE.extra.d" "$ESP/EFI/Linux"
    touch "$ESP/$ESP_IMAGE" "$ESP/$ESP_IMAGE.new" "$ESP/$ESP_IMAGE.extra.d/root.addon.efi" \
        "$ESP/$ESP_IMAGE.extra.d/console.addon.efi" "$ESP/EFI/Linux/arch-linux.efi"
    esp_remove "$ESP"
    [ ! -e "$ESP/$ESP_IMAGE" ]
    [ ! -e "$ESP/$ESP_IMAGE.new" ]
    [ ! -e "$ESP/$ESP_IMAGE.extra.d/root.addon.efi" ]
    [ -e "$ESP/$ESP_IMAGE.extra.d/console.addon.efi" ]
    [ -e "$ESP/EFI/Linux/arch-linux.efi" ]
    # The directory goes when the addon was its last file
    rm "$ESP/$ESP_IMAGE.extra.d/console.addon.efi"
    touch "$ESP/$ESP_IMAGE" "$ESP/$ESP_IMAGE.extra.d/root.addon.efi"
    esp_remove "$ESP"
    [ ! -e "$ESP/$ESP_IMAGE.extra.d" ]
    # Fails when the image stays
    mkdir "$ESP/$ESP_IMAGE"
    run ! esp_remove "$ESP"
}

@test "oneshot_pending: while a one-shot boot waits for the next boot" {
    run ! oneshot_pending
    fake_oneshot arch-recovery.efi
    oneshot_pending
    [ "$(loader_var LoaderEntryOneShot)" = arch-recovery.efi ]
}
