# The recovery menu with its snapshot and kernel pickers, shown by
# fzf in kmscon. Every action reads the installed system anew from
# $SYSROOT: a rollback from the menu mounts the restored root there.
# shellcheck shell=bash

# fzf with the look of every screen of the menu. The texts in the preview
# panes are folded to the pane's width at spaces. Shift+Up/Down (fzf's
# default) and Shift+PgUp/PgDn scroll them.
menu_fzf() {
    fzf --border=rounded --border-label=" $LABEL " --header-first --no-info --no-multi \
        --no-sort --margin=15%,20% --pointer='>' --prompt='Recovery > ' --reverse \
        --bind=shift-page-up:preview-page-up,shift-page-down:preview-page-down "$@"
}

# A screen with the line $1, the text $2 in a pane below it and the choices
# $3... Prints the chosen one, fails on Esc.
choose_message() {
    local -a opts=(--header="$1" --disabled --prompt='')
    if [[ -n $2 ]]; then
        # shellcheck disable=SC2016 # expanded by the shell of the preview
        opts+=('--preview-window=down,65%,noinfo'
            --preview='printf "%s\n" "$MENU_TEXT" | fold -s -w "$FZF_PREVIEW_COLUMNS"')
    fi
    printf '%s\n' "${@:3}" | MENU_TEXT=$2 menu_fzf "${opts[@]}"
}

# A screen with the line $1 and the text $2 in a pane below it, until the
# user goes back to the menu
show_message() {
    choose_message "$1" "${2-}" 'Back to the menu' >/dev/null
    return 0
}

# The menu's entries, tab-separated: action, text, description
menu_entries() {
    printf '%s\t%s\t%s\n' \
        boot '1. Boot a snapshot' \
        'Try a snapshot. Changes to / are gone at the next boot. /home stays the current one. From there you can roll back to it.' \
        rollback '2. Roll back to a snapshot' \
        'Restore the system from a snapshot, when you know which one works or booting it fails.' \
        chroot '3. Chroot into the system' \
        'Repair the installed system in a container, with its fstab mounted. Ctrl+] three times leaves.' \
        reboot '4. Reboot' 'Restart the computer.'
}

# Let the user choose a snapshot that holds a kernel, with the header $1.
# Prints its number.
choose_snapshot() {
    local entries choice
    entries=$(snapshot_entries)
    if [[ -z $entries ]]; then
        show_message 'No snapshot with a kernel found' \
            "The menu lists the snapshots of Snapper's root config in /.snapshots that hold a kernel."
        return 1
    fi
    # shellcheck disable=SC2016 # expanded by the shell of the preview
    choice=$(menu_fzf --delimiter='\t' --with-nth=2 --exact --header="$1" \
        --preview-window=down,50%,noinfo \
        --preview='printf "Type: %s\nDescription: %s\nKernels: %s\n" {3} {4} {5} |
            fold -s -w "$FZF_PREVIEW_COLUMNS"' <<< "$entries") || return 1
    printf '%s\n' "${choice%%$'\t'*}"
}

# Let the user choose a kernel of the snapshot number $1. Prints its version.
choose_kernel() {
    local kver pkgbase choice
    choice=$(tree_kernels "$(snapshot_dir "$1")" |
        while IFS=$'\t' read -r kver pkgbase; do
            printf '%s\t%s %s\n' "$kver" "$pkgbase" "$kver"
        done | menu_fzf --delimiter='\t' --with-nth=2 --header="Choose a kernel of snapshot #$1") ||
        return 1
    printf '%s\n' "${choice%%$'\t'*}"
}

menu_boot() {
    local num kver
    num=$(choose_snapshot 'Choose a snapshot to boot') &&
        kver=$(choose_kernel "$num") || return 0
    boot_snapshot "$num" "$kver"
}

menu_rollback() {
    local num
    num=$(choose_snapshot 'Choose a snapshot to roll back to') || return 0
    rollback_snapshot "$num"
}

# Reboot and wait for it: the menu must not end (see run_menu)
menu_reboot() {
    local out
    if ! out=$(systemctl reboot 2>&1); then
        show_message 'The reboot failed' "$out"
        return 1
    fi
    sleep infinity
}

# Show the menu and run the chosen action, with the layout tip for kmscon's
# keyboard layouts $1. Esc shows the menu again.
menu_once() {
    local choice tip
    local -a header=()
    if tip=$(layout_tip "${1-}"); then
        header=(--header="$tip")
    fi
    # shellcheck disable=SC2016 # expanded by the shell of the preview
    choice=$(menu_entries | menu_fzf --delimiter='\t' --with-nth=2 "${header[@]}" \
        --preview='printf "%s\n" {3} | fold -s -w "$FZF_PREVIEW_COLUMNS"' \
        --preview-window=down,30%,noinfo --preview-label=' Description ') || return 0
    case ${choice%%$'\t'*} in
        boot) menu_boot ;;
        rollback) menu_rollback ;;
        chroot) chroot_system ;;
        reboot) menu_reboot ;;
    esac
}

# True when a hibernated system waits to resume: systemd sets this EFI
# variable when it hibernates and deletes it before it resumes
hibernated() {
    [[ -e $SYS_EFI/efivars/HibernateLocation-8cf2644b-4b0b-428f-9387-6d876050dc67 ]]
}

# The warning before the menu when a hibernated system waits to resume: its
# memory holds the state of its mounted file systems. Esc shows it again.
warn_hibernated() {
    local choice
    hibernated || return 0
    while :; do
        choice=$(choose_message 'A hibernated system waits to resume' \
            'A rollback, the chroot and a booted snapshot can damage its file systems. Reboot and start that system first.' \
            'Reboot' 'Continue to the menu')
        case $choice in
            Reboot) menu_reboot ;;
            'Continue to the menu') return 0 ;;
        esac
    done
}

# The menu until the reboot, for kmscon's keyboard layouts $1. When it ends,
# kmscon and the recovery's service end too. The service's failure action
# could replace the reboot job then. Ctrl+C and Ctrl+\ stop only the
# command that runs, Ctrl+Z nothing.
run_menu() {
    trap : INT QUIT
    trap '' TSTP
    warn_hibernated
    while :; do
        menu_once "${1-}" || :
    done
}
