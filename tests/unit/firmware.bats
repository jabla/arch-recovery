#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
}

# entry <number> <path and printed optional data> [<data bytes>]: an entry on
# the ESP of ai45-luks as efibootmgr -v lists it (dp line shortened)
entry() {
    printf 'Boot%s* Arch Linux Recovery\tHD(1,GPT,3dc3f1ef-c2ae-4564-9e9b-2401875f2f50,0x800,0x200000)/%s\n' "$1" "$2"
    printf '      dp: 04 01 2a 00 / 04 04 / 7f ff 04 00\n'
    [[ -z ${3-} ]] || printf '    data: %s\n' "$3"
}

@test "fw_loader: the image path on the ESP with backslashes" {
    [ "$(fw_loader)" = '\EFI\Linux\arch-recovery.efi' ]
}

@test "esp_partition: disk, partition number and PARTUUID of the ESP" {
    fake_system ai45-luks
    [ "$(esp_partition "$ESP")" = "vda 1 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50" ]
}

@test "find_entries: the entry of a loader on the ESP partition (recorded efibootmgr -v)" {
    local list=$FIXTURES/ai45-luks/efibootmgr-v.txt
    run find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 '\EFI\systemd\systemd-bootx64.efi' < "$list"
    [ "$output" = 000A ]
    run find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 '\EFI\systemd\systemd-boot-fallbackx64.efi' < "$list"
    [ "$output" = 000B ]
}

@test "find_entries: nothing for another loader or another partition" {
    local list=$FIXTURES/ai45-luks/efibootmgr-v.txt
    [ -z "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$list")" ]
    [ -z "$(find_entries a329698d-7f43-42b6-b6cd-86cfaf5b1f50 '\EFI\systemd\systemd-bootx64.efi' < "$list")" ]
}

@test "find_entries: case of path and UUID, inactive entries, a slash in the label" {
    printf 'Boot0003  Recovery A/B\tHD(1,GPT,3DC3F1EF-C2AE-4564-9E9B-2401875F2F50,0x800,0x200000)/\\EFI\\LINUX\\ARCH-RECOVERY.EFI\n' > "$BATS_TEST_TMPDIR/list"
    [ "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$BATS_TEST_TMPDIR/list")" = 0003 ]
}

@test "find_entries: case folds as in the C locale, also in a Turkish one" {
    printf 'Boot0003* Arch Linux Recovery\tHD(1,GPT,3DC3F1EF-C2AE-4564-9E9B-2401875F2F50,0x800,0x200000)/\\EFI\\LINUX\\ARCH-RECOVERY.EFI\n' > "$BATS_TEST_TMPDIR/list"
    turkish_locale
    [ "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$BATS_TEST_TMPDIR/list")" = 0003 ]
}

@test "find_entries: a path in a File() node" {
    printf 'Boot0004* Arch Linux Recovery\tHD(1,GPT,3dc3f1ef-c2ae-4564-9e9b-2401875f2f50,0x800,0x200000)/File(\\EFI\\Linux\\arch-recovery.efi)\n' > "$BATS_TEST_TMPDIR/list"
    [ "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$BATS_TEST_TMPDIR/list")" = 0004 ]
}

@test "find_entries: an entry with the full device path, the HD() node after the controller's" {
    {
        printf 'Boot0007* Arch Linux Recovery\tPciRoot(0x0)/Pci(0x1d,0x0)/Pci(0x0,0x0)/NVMe(0x1,00-25-38-5A-91-B0-34-12)/HD(1,GPT,3dc3f1ef-c2ae-4564-9e9b-2401875f2f50,0x800,0x200000)/\\EFI\\Linux\\arch-recovery.efi\n'
        printf '      dp: 02 01 0c 00 d0 41 03 0a 00 00 00 00 / 01 01 06 00 00 1d / 01 01 06 00 00 00 / 03 17 10 00 01 00 00 00 00 25 38 5a 91 b0 34 12 / 04 01 2a 00 / 04 04 / 7f ff 04 00\n'
        printf 'Boot0008* Arch Linux Recovery\tPciRoot(0x0)/Pci(0x1f,0x2)/Sata(0x0,0xFFFF,0x0)/HD(2,GPT,a329698d-7f43-42b6-b6cd-86cfaf5b1f50,0x200800,0x200000)/\\EFI\\Linux\\arch-recovery.efi\n'
        printf '      dp: 02 01 0c 00 d0 41 03 0a 00 00 00 00 / 01 01 06 00 02 1f / 03 12 0a 00 00 00 ff ff 00 00 / 04 01 2a 00 / 04 04 / 7f ff 04 00\n'
    } > "$BATS_TEST_TMPDIR/list"
    [ "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$BATS_TEST_TMPDIR/list")" = 0007 ]
}

@test "find_entries: the loader followed by optional data as text, hex or GUID" {
    {
        entry 0003 '\EFI\Linux\arch-recovery.efi'
        entry 0004 '\EFI\Linux\arch-recovery.efiRC' '52 43'
        entry 0005 '\EFI\Linux\arch-recovery.efi0100ff' '01 00 ff'
        entry 0006 '\EFI\Linux\arch-recovery.efi{auto_created_boot_option}' \
            '4e ac 08 81 11 9f 59 4d 85 0e e2 1a 52 2c 59 b2'
        entry 0007 'File(\EFI\Linux\arch-recovery.efi)RC' '52 43'
        entry 0008 '\EFI\Linux\arch-recovery.efi'
    } > "$BATS_TEST_TMPDIR/list"
    run find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$BATS_TEST_TMPDIR/list"
    [ "$output" = "$(printf '%s\n' 0003 0004 0005 0006 0007 0008)" ]
}

@test "find_entries: not a file whose name only starts with the loader's" {
    {
        entry 0003 '\EFI\Linux\arch-recovery.efi.new'
        entry 0004 '\EFI\Linux\arch-recovery.efi.newRC' '52 43'
        entry 0005 '\EFI\Linux\arch-recovery.efi0a0b' '0b'
        entry 0006 '\EFI\Linux\arch-recovery.efi.d{auto_created_boot_option}' \
            '4e ac 08 81 11 9f 59 4d 85 0e e2 1a 52 2c 59 b2'
        entry 0007 'File(\EFI\Linux\arch-recovery.efi.new)'
        entry 0008 'File(\EFI\Linux\arch-recovery.efi.new)RC' '52 43'
    } > "$BATS_TEST_TMPDIR/list"
    [ -z "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$BATS_TEST_TMPDIR/list")" ]
}

@test "hd_is_partition: MBR disk signature and partition number" {
    hd_is_partition 1 mbr 0xa1b2c3d 0a1b2c3d-01
    run ! hd_is_partition 2 mbr 0xa1b2c3d 0a1b2c3d-01
    run ! hd_is_partition 1 mbr 0xa1b2c3e 0a1b2c3d-01
    # shellcheck disable=SC2016
    run ! hd_is_partition 1 mbr 'a[$(touch x)]' 0a1b2c3d-01
    run ! hd_is_partition 1 gpt 0a1b2c3d-01 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50
}

@test "ensure_firmware_entry: creates the entry and appends it to BootOrder" {
    fake_system ai45-luks
    ensure_firmware_entry "$ESP"
    called "^efibootmgr -q --create-only --disk /dev/vda --part 1 --loader \\\\EFI\\\\Linux\\\\arch-recovery.efi --label Arch Linux Recovery$"
    grep -qxF 'BootOrder: 000A,000B,0000,0001,0009,0002,0003,0004,0005,0006,1000' "$FAKE/nvram"
    [ "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$FAKE/nvram")" = 1000 ]
}

@test "ensure_firmware_entry: leaves an existing entry alone" {
    fake_system ai45-luks
    ensure_firmware_entry "$ESP"
    : > "$CALLS"
    ensure_firmware_entry "$ESP"
    run ! called '--create-only|--bootorder'
}

@test "ensure_firmware_entry: an existing entry that BootOrder lacks is appended to it" {
    fake_system ai45-luks
    ensure_firmware_entry "$ESP"
    efibootmgr -q --bootorder 000A,000B,0000,0001,0009,0002,0003,0004,0005,0006
    : > "$CALLS"
    ensure_firmware_entry "$ESP"
    run ! called '--create-only'
    grep -qxF 'BootOrder: 000A,000B,0000,0001,0009,0002,0003,0004,0005,0006,1000' "$FAKE/nvram"
}

@test "ensure_firmware_entry: fails while efibootmgr refuses the new BootOrder, the next try takes the entry it created" {
    fake_system ai45-luks
    # A number without a Boot#### variable
    sed -i 's/^BootOrder: .*/&,00FF/' "$FAKE/nvram"
    run ! ensure_firmware_entry "$ESP"
    [ "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$FAKE/nvram")" = 1000 ]
    run ! ensure_firmware_entry "$ESP"
    sed -i 's/,00FF$//' "$FAKE/nvram"
    ensure_firmware_entry "$ESP"
    grep -qxF 'BootOrder: 000A,000B,0000,0001,0009,0002,0003,0004,0005,0006,1000' "$FAKE/nvram"
    [ "$(grep -c -- '--create-only' "$CALLS")" -eq 1 ]
}

@test "ensure_firmware_entry: fails without EFI variables" {
    fake_system ai45-luks
    rm "$FAKE/nvram"
    run ! ensure_firmware_entry "$ESP"
}

@test "remove_firmware_entries: deletes only the image's entries" {
    fake_system ai45-luks
    sed -i 's/^BootOrder: .*/&,0007/' "$FAKE/nvram"
    printf 'Boot0007* Arch Linux Recovery\tHD(1,GPT,3dc3f1ef-c2ae-4564-9e9b-2401875f2f50,0x800,0x200000)/\\EFI\\Linux\\other.efi\n' >> "$FAKE/nvram"
    ensure_firmware_entry "$ESP"
    remove_firmware_entries "$ESP"
    called '^efibootmgr -q --bootnum 1000 --delete-bootnum$'
    [ -z "$(find_entries 3dc3f1ef-c2ae-4564-9e9b-2401875f2f50 "$(fw_loader)" < "$FAKE/nvram")" ]
    grep -q '^Boot0007\* Arch Linux Recovery' "$FAKE/nvram"
    grep -qxF 'BootOrder: 000A,000B,0000,0001,0009,0002,0003,0004,0005,0006,0007' "$FAKE/nvram"
}
