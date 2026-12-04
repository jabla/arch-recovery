#!/usr/bin/env bats

load helpers
load sysroot

setup() {
    setup_lib
    fake_sysroot
    CONF=$SYSROOT/etc/vconsole.conf
    cp "$FIXTURES/ai45-snapper/kbd-model-map.txt" "$KBD_MODEL_MAP"
}

@test "xkb_layouts: the system's layouts, then us when they lack it" {
    printf 'XKBLAYOUT=de\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = de,us ]
    printf 'XKBLAYOUT="de,fr"\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = de,fr,us ]
    printf 'XKBLAYOUT=fr,us\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = fr,us ]
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf.txt" "$CONF"
    [ "$(xkb_layouts "$CONF")" = us ]
}

@test "xkb_layouts: us without vconsole.conf, XKBLAYOUT or KEYMAP" {
    [ "$(xkb_layouts "$CONF")" = us ]
    printf 'FONT=default8x16\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = us ]
    printf 'KEYMAP=\nXKBLAYOUT=\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = us ]
}

@test "system_xkb: KEYMAP alone gives the layout and variant of systemd's table" {
    printf 'KEYMAP=de-latin1\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "de " ]
    printf 'KEYMAP=de-latin1-nodeadkeys\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "de nodeadkeys" ]
    printf 'KEYMAP="fr"\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "fr " ]
    # the first of two rows, layouts and variants as lists
    printf 'KEYMAP=dvorak\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "us dvorak" ]
    printf 'KEYMAP=bg_pho-utf8\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "bg,us ,phonetic" ]
}

@test "system_xkb: no layout for a keymap the table lacks or without the table" {
    printf 'KEYMAP=xx-unknown\n' > "$CONF"
    run system_xkb "$CONF"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    printf 'KEYMAP=de-latin1\n' > "$CONF"
    rm "$KBD_MODEL_MAP"
    run system_xkb "$CONF"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "system_xkb: rows of fewer than five fields and comments do not count, as for localectl" {
    printf '%s\n' '# de-latin1 fr pc105 - x' 'de-latin1 fr pc105 -' '  de-latin1  ch  pc105  fr  x' \
        > "$KBD_MODEL_MAP"
    printf 'KEYMAP=de-latin1\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "ch fr" ]
    printf 'KEYMAP=#\n' > "$CONF"
    run system_xkb "$CONF"
    [ "$status" -eq 1 ]
}

@test "system_xkb: XKBLAYOUT and XKBVARIANT win over KEYMAP" {
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf-de.txt" "$CONF"
    [ "$(system_xkb "$CONF")" = "de nodeadkeys" ]
    printf 'KEYMAP=de-latin1-nodeadkeys\nXKBLAYOUT=fr\n' > "$CONF"
    [ "$(system_xkb "$CONF")" = "fr " ]
    printf 'KEYMAP=de-latin1\nXKBLAYOUT=us\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = us ]
}

@test "xkb_layouts: KEYMAP alone, then us unless the table's layouts have it" {
    printf 'KEYMAP=de-latin1\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = de,us ]
    printf 'KEYMAP=fr\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = fr,us ]
    printf 'KEYMAP=ru\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = ru,us ]
    printf 'KEYMAP=xx-unknown\n' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = us ]
}

@test "xkb_layouts: XKBLAYOUT as the last line without a newline counts" {
    printf 'KEYMAP=de\nXKBLAYOUT=de' > "$CONF"
    [ "$(xkb_layouts "$CONF")" = de,us ]
}

@test "kmscon_xkb_args: layouts, Alt+Shift between them, the variant when set" {
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf-de.txt" "$CONF"
    [ "$(kmscon_xkb_args "$CONF")" = "$(printf '%s\n' --xkb-layout=de,us \
        --xkb-options=grp:alt_shift_toggle --xkb-variant=nodeadkeys)" ]
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf.txt" "$CONF"
    [ "$(kmscon_xkb_args "$CONF")" = "$(printf '%s\n' --xkb-layout=us \
        --xkb-options=grp:alt_shift_toggle)" ]
}

@test "kmscon_xkb_args: KEYMAP alone, the table's variant when it has one" {
    printf 'KEYMAP=de-latin1-nodeadkeys\n' > "$CONF"
    [ "$(kmscon_xkb_args "$CONF")" = "$(printf '%s\n' --xkb-layout=de,us \
        --xkb-options=grp:alt_shift_toggle --xkb-variant=nodeadkeys)" ]
    printf 'KEYMAP=de-latin1\n' > "$CONF"
    [ "$(kmscon_xkb_args "$CONF")" = "$(printf '%s\n' --xkb-layout=de,us \
        --xkb-options=grp:alt_shift_toggle)" ]
    printf 'KEYMAP=xx-unknown\n' > "$CONF"
    [ "$(kmscon_xkb_args "$CONF")" = "$(printf '%s\n' --xkb-layout=us \
        --xkb-options=grp:alt_shift_toggle)" ]
}

@test "layout_tip: only when Alt+Shift has a second layout" {
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf-de.txt" "$CONF"
    [ "$(layout_tip "$(xkb_layouts "$CONF")")" = 'Alt+Shift switches the keyboard layout' ]
    printf 'KEYMAP=de-latin1\n' > "$CONF"
    [ "$(layout_tip "$(xkb_layouts "$CONF")")" = 'Alt+Shift switches the keyboard layout' ]
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf.txt" "$CONF"
    run layout_tip "$(xkb_layouts "$CONF")"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "menu_once: the layout tip in the menu's header only with a second layout" {
    answer_fzf ESC
    menu_once de,us
    called "^fzf .*--header=Alt\+Shift switches the keyboard layout "
    : > "$CALLS"
    answer_fzf ESC
    menu_once us
    called '^fzf '
    run ! called '--header='
}

@test "menu_once: the tip follows kmscon's layouts, not the root a rollback restored" {
    printf 'KEYMAP=us\n' > "$CONF"
    answer_fzf ESC
    menu_once de,us
    called "^fzf .*--header=Alt\+Shift switches the keyboard layout "
    cp "$FIXTURES/ai45-luks/etc-vconsole.conf-de.txt" "$CONF"
    : > "$CALLS"
    answer_fzf ESC
    menu_once us
    run ! called '--header='
}
