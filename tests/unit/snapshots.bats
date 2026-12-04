#!/usr/bin/env bats

load helpers
load sysroot

setup() {
    setup_lib
    fake_sysroot
}

# The first field of each line of $output
numbers() {
    local line
    for line in "${lines[@]}"; do
        printf '%s ' "${line%%$'\t'*}"
    done
}

@test "xml_text: Snapper's escapes of non-ASCII text, & and <>" {
    [ "$(xml_text 'before tweaks: Gr&#xFC;&#xDF;e &amp; &lt;test&gt;')" = 'before tweaks: Grüße & <test>' ]
    # Also when the caller's locale is not UTF-8
    [ "$(LC_ALL=C xml_text 'Gr&#xFC;&#xDF;e')" = 'Grüße' ]
}

@test "xml_text: a decoded & starts no reference, decoding ends" {
    # shellcheck disable=SC2016 # expanded by the inner bash
    run timeout 5 bash -c '. "$1"; xml_text "A &#x26; B &#x26;#x41; C"' _ "$REPO/lib/snapshots.sh"
    [ "$status" -eq 0 ]
    [ "$output" = 'A & B &#x41; C' ]
}

@test "xml_text: decimal and named references decoded, unknown ones and a bare & kept" {
    [ "$(xml_text '&#252; &quot;&apos; &bogus; a & b &amp c')" = "ü \"' &bogus; a & b &amp c" ]
}

@test "xml_text: control characters become spaces" {
    [ "$(xml_text $'a\tb\nc\033[1m&#x1b;d')" = 'a b c [1m d' ]
}

@test "read_snapper_info: number, date, type and description of an info.xml" {
    local -A s
    read_snapper_info "$SYSROOT/.snapshots/5/info.xml" s
    [ "${s[num]}" = 5 ]
    [ "${s[date]}" = '2026-12-01 21:59:13' ]
    [ "${s[type]}" = post ]
    [ "${s[description]}" = 'linux openssl openssl-3' ]
}

@test "read_snapper_info: a description over two lines, a missing element, no file" {
    local -A s
    printf '<snapshot>\n  <type>single</type>\n  <description>first\nsecond</description>\n</snapshot>\n' \
        > "$FAKE/info.xml"
    read_snapper_info "$FAKE/info.xml" s
    [ "${s[description]}" = 'first second' ]
    [ -z "${s[num]-}" ]
    run read_snapper_info "$FAKE/missing.xml" s
    [ "$status" -eq 1 ]
}

@test "target_tz: the installed system's /etc/localtime, links resolved inside it" {
    [ "$(target_tz)" = "$SYSROOT/usr/share/zoneinfo/Test/Zone" ]
    ln -sfn ../usr/share/zoneinfo/Test/Zone "$SYSROOT/etc/localtime"
    [ "$(target_tz)" = "$SYSROOT/etc/../usr/share/zoneinfo/Test/Zone" ]
    rm "$SYSROOT/etc/localtime"
    [ "$(target_tz)" = "$SYSROOT/etc/localtime" ]
}

@test "local_date: Snapper's UTC date in the local time of the installed system" {
    local tz=$SYSROOT/usr/share/zoneinfo/Test/Zone
    [ "$(local_date "$tz" '2026-12-01 21:59:13')" = '2026-12-01 22:59' ]
    [ "$(local_date "$tz" '2026-07-01 10:00:00')" = '2026-07-01 12:00' ]
    # No /etc/localtime: UTC
    [ "$(local_date "$SYSROOT/etc/missing" '2026-12-01 21:59:13')" = '2026-12-01 21:59' ]
}

@test "local_date: other text stays as it is, no date stays empty" {
    local tz=$SYSROOT/usr/share/zoneinfo/Test/Zone
    [ "$(local_date "$tz" yesterday)" = yesterday ]
    [ -z "$(local_date "$tz" '')" ]
}

@test "tree_kernels: version and pkgbase of each kernel, the newest first" {
    fake_kernel 5 6.12.60-1-lts linux-lts
    fake_kernel 5 10.0.1-arch1-1 linux-mainline
    run tree_kernels "$(snapshot_dir 5)"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '%s\t%s\n' 10.0.1-arch1-1 linux-mainline 7.3.6-arch1-2 linux \
        6.12.60-1-lts linux-lts)" ]
}

@test "tree_kernels: no kernel without vmlinuz or pkgbase, as for mkinitcpio" {
    local modules
    modules=$(snapshot_dir 1)/usr/lib/modules
    mkdir -p "$modules"/{7.2.0-arch1-1,7.1.0-arch1-1,7.0.0-arch1-1}
    : > "$modules/7.2.0-arch1-1/vmlinuz"
    echo linux > "$modules/7.1.0-arch1-1/pkgbase"
    : > "$modules/7.0.0-arch1-1/vmlinuz"
    : > "$modules/7.0.0-arch1-1/pkgbase"
    run tree_kernels "$(snapshot_dir 1)"
    [ "$output" = "$(printf '7.3.6-arch1-1\tlinux')" ]
}

@test "tree_kernels: a pkgbase file without a newline" {
    fake_kernel 1 7.3.6-zen1-1-zen x
    printf linux-zen > "$(snapshot_dir 1)/usr/lib/modules/7.3.6-zen1-1-zen/pkgbase"
    run tree_kernels "$(snapshot_dir 1)"
    [[ $output == *"$(printf '7.3.6-zen1-1-zen\tlinux-zen')"* ]]
}

@test "tree_kernel_list: pkgbase and version of each kernel with the newest first, empty without one" {
    fake_kernel 5 6.12.60-1-lts linux-lts
    [ "$(tree_kernel_list "$(snapshot_dir 5)")" = 'linux 7.3.6-arch1-2, linux-lts 6.12.60-1-lts' ]
    mkdir -p "$FAKE/empty"
    run tree_kernel_list "$FAKE/empty"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "snapshot_entries: newest first with number, local date and description" {
    run snapshot_entries
    [ "$status" -eq 0 ]
    [ "$(numbers)" = '5 4 3 2 1 ' ]
    [ "${lines[0]}" = "$(printf '%s\t%s\t%s\t%s\t%s' 5 '#5     2026-12-01 22:59  linux openssl openssl-3' \
        post 'linux openssl openssl-3' 'linux 7.3.6-arch1-2')" ]
    [ "${lines[3]}" = "$(printf '%s\t%s\t%s\t%s\t%s' 2 '#2     2026-12-01 22:58  before tweaks: Grüße & <test>' \
        single 'before tweaks: Grüße & <test>' 'linux 7.3.6-arch1-1')" ]
    [ "${lines[4]}" = "$(printf '%s\t%s\t%s\t%s\t%s' 1 '#1     2026-11-30 09:16  mpdecimal openssl-3 python snap-pac' \
        single 'mpdecimal openssl-3 python snap-pac' 'linux 7.3.6-arch1-1')" ]
}

@test "snapshot_entries: all kernels of a snapshot" {
    fake_kernel 4 6.12.60-1-lts linux-lts
    run snapshot_entries
    [[ ${lines[1]} == *$'\t'"linux 7.3.6-arch1-1, linux-lts 6.12.60-1-lts" ]]
}

@test "snapshot_entries: no snapshot without a kernel, none of /home" {
    # A snapshot of the root config without kernels
    mkdir -p "$SYSROOT/.snapshots/6/snapshot/etc"
    cp "$FIXTURES/ai45-snappac-used/snapper-root-1-info.xml" "$SYSROOT/.snapshots/6/info.xml"
    # A snapshot of the home config, even with what looks like a kernel
    mkdir -p "$SYSROOT/home/.snapshots/1/snapshot/usr/lib/modules/7.3.6-arch1-1"
    cp "$FIXTURES/ai45-snappac-used/snapper-home-1-info.xml" "$SYSROOT/home/.snapshots/1/info.xml"
    touch "$SYSROOT/home/.snapshots/1/snapshot/usr/lib/modules/7.3.6-arch1-1/"{vmlinuz,pkgbase}
    run snapshot_entries
    [ "$(numbers)" = '5 4 3 2 1 ' ]
}

@test "snapshot_entries: numbers sort as numbers, other names are no snapshots" {
    local n
    for n in 9 10 '1*' '[2]' x; do
        mkdir -p "$SYSROOT/.snapshots/$n"
        cp "$SYSROOT/.snapshots/1/info.xml" "$SYSROOT/.snapshots/$n/"
        fake_kernel "$n" 7.3.6-arch1-1 linux
    done
    run snapshot_entries
    [ "$(numbers)" = '10 9 5 4 3 2 1 ' ]
}

@test "snapshot_entries: a snapshot without info.xml is none of Snapper's" {
    rm "$SYSROOT/.snapshots/3/info.xml"
    run snapshot_entries
    [ "$(numbers)" = '5 4 2 1 ' ]
}

@test "snapshot_entries: nothing without /.snapshots" {
    rm -r "$SYSROOT/.snapshots"
    run snapshot_entries
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}
