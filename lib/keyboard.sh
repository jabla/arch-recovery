# The installed system's keyboard layout in the recovery's terminal: XKBLAYOUT
# and XKBVARIANT of its vconsole.conf for kmscon, with US as the layout that
# Alt+Shift switches to. Without XKBLAYOUT the layout and variant of its
# KEYMAP in systemd's table. The console's keymap (the LUKS prompt) comes from
# vconsole.keymap= of the image's command line.
# shellcheck shell=bash

# The system's XKB layout and variant in the vconsole.conf $1, as the line
# "<layout> <variant>" with an empty variant for none: XKBLAYOUT and
# XKBVARIANT. Without XKBLAYOUT its KEYMAP as localectl converts it, from the
# first row for the keymap with five fields or more in the table
# $KBD_MODEL_MAP ("-" is no variant). Fails when neither gives a layout.
system_xkb() {
    local layout variant keymap map rest
    if layout=$(env_value "$1" XKBLAYOUT) && [[ -n $layout ]]; then
        variant=$(env_value "$1" XKBVARIANT) || variant=
        printf '%s %s\n' "$layout" "$variant"
        return 0
    fi
    keymap=$(env_value "$1" KEYMAP) && [[ -n $keymap && -r $KBD_MODEL_MAP ]] || return 1
    while read -r map layout _ variant rest; do
        if [[ $map == "$keymap" && $map != '#'* && -n $rest ]]; then
            [[ $variant != - ]] || variant=
            printf '%s %s\n' "$layout" "$variant"
            return 0
        fi
    done < "$KBD_MODEL_MAP"
    return 1
}

# The XKB layouts for the vconsole.conf $1: the system's, then us unless it has it
xkb_layouts() {
    local layouts
    read -r layouts _ < <(system_xkb "$1") || layouts=
    if [[ ,$layouts, != *,us,* ]]; then
        layouts=${layouts:+$layouts,}us
    fi
    printf '%s\n' "$layouts"
}

# kmscon's keyboard options for the vconsole.conf $1, one per line
kmscon_xkb_args() {
    local variant
    printf '%s\n' "--xkb-layout=$(xkb_layouts "$1")" --xkb-options=grp:alt_shift_toggle
    read -r _ variant < <(system_xkb "$1") || variant=
    if [[ -n $variant ]]; then
        printf '%s\n' "--xkb-variant=$variant"
    fi
}

# The tip for the menu when Alt+Shift has a second layout to switch to among
# the layouts $1 (xkb_layouts, as kmscon got them). Fails without one.
layout_tip() {
    [[ $1 == *,* ]] || return 1
    printf '%s\n' 'Alt+Shift switches the keyboard layout'
}
