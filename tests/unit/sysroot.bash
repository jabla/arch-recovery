# Helpers of the menu tests: the installed system at $SYSROOT as the
# recovery sees it and fzf answering from a list
# shellcheck shell=bash

# The root of ai45-snappac-used at $SYSROOT: Snapper snapshots 1-5 with
# their info.xml and kernels, /etc/fstab and its mount points, local time
# Europe/Berlin under a zone name the test machine lacks
fake_sysroot() {
    local src=$FIXTURES/ai45-snappac-used n line dir
    SYSROOT=$FAKE/sysroot
    mkdir -p "$SYSROOT"/{etc,boot,home,var/cache/pacman/pkg,var/log,usr/share/zoneinfo/Test}
    for n in 1 2 3 4 5; do
        mkdir -p "$SYSROOT/.snapshots/$n/snapshot"
        cp "$src/snapper-root-$n-info.xml" "$SYSROOT/.snapshots/$n/info.xml"
    done
    while IFS= read -r line; do
        dir=$SYSROOT${line%/pkgbase:*}
        mkdir -p "$dir"
        printf '%s\n' "${line##*:}" > "$dir/pkgbase"
        : > "$dir/vmlinuz"
    done < "$src/snapshots-pkgbase.txt"
    cp "$src/etc-fstab.txt" "$SYSROOT/etc/fstab"
    cp /usr/share/zoneinfo/Europe/Berlin "$SYSROOT/usr/share/zoneinfo/Test/Zone"
    ln -s /usr/share/zoneinfo/Test/Zone "$SYSROOT/etc/localtime"
}

# A kernel $2 of the package $3 in the snapshot $1
fake_kernel() {
    local dir=$SYSROOT/.snapshots/$1/snapshot/usr/lib/modules/$2
    mkdir -p "$dir"
    printf '%s\n' "$3" > "$dir/pkgbase"
    : > "$dir/vmlinuz"
}

# The answers of fzf in the order of its calls: an ERE for the entry to
# choose, ESC for Esc
answer_fzf() {
    printf '%s\n' "$@" >> "$FAKE/fzf-answers"
}

# fzf of the tests: logs its arguments (and the text of show_message) to
# $CALLS and its entries to $FAKE/fzf-input. It prints the first entry that
# matches the next answer, without answers the first entry (Enter).
fzf() {
    local input answer=
    input=$(cat)
    printf 'fzf %s\n' "$*" >> "$CALLS"
    if [[ -n ${MENU_TEXT-} ]]; then
        printf 'fzf-text %s\n' "$MENU_TEXT" >> "$CALLS"
    fi
    printf '%s\n' "$input" >> "$FAKE/fzf-input"
    if [[ -s $FAKE/fzf-answers ]]; then
        answer=$(head -n 1 "$FAKE/fzf-answers")
        sed -i 1d "$FAKE/fzf-answers"
    fi
    [[ $answer != ESC ]] || return 130
    grep -m 1 -E -- "$answer" <<< "$input" || return 1
}
