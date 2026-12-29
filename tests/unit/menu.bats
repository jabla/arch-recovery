#!/usr/bin/env bats

load helpers
load sysroot

setup() {
    setup_lib
    fake_sysroot
}

# The actions as the menu runs them, logged instead
fake_actions() {
    menu_boot() { echo "menu_boot" >> "$CALLS"; }
    menu_rollback() { echo "menu_rollback" >> "$CALLS"; }
    chroot_system() { echo "chroot_system" >> "$CALLS"; }
    menu_reboot() { echo "menu_reboot" >> "$CALLS"; }
}

# What the menu would boot or roll back to, logged instead
fake_snapshot_actions() {
    boot_snapshot() { echo "boot_snapshot $*" >> "$CALLS"; }
    rollback_snapshot() { echo "rollback_snapshot $*" >> "$CALLS"; }
}

# systemctl and sleep, logged. systemctl fails when $FAKE/reboot-fails exists.
fake_reboot() {
    systemctl() {
        echo "systemctl $*" >> "$CALLS"
        if [[ -f $FAKE/reboot-fails ]]; then
            echo "Failed to reboot" >&2
            return 1
        fi
    }
    sleep() { echo "sleep $*" >> "$CALLS"; }
}

# menu_once, logged with the traps it sees. It fails, the third one ends
# the menu.
fake_menu_once() {
    menu_once() {
        echo once >> "$CALLS"
        trap -p INT QUIT TSTP > "$FAKE/traps"
        if (( $(grep -c once "$CALLS") == 3 )); then
            exit 7
        fi
        return 1
    }
}

# A hibernated system waits to resume
fake_hibernated() {
    mkdir -p "$SYS_EFI/efivars"
    touch "$SYS_EFI/efivars/HibernateLocation-8cf2644b-4b0b-428f-9387-6d876050dc67"
}

@test "menu: boot a snapshot, roll back, chroot, reboot, numbered, each described" {
    local description
    run menu_entries
    [ "${#lines[@]}" -eq 4 ]
    [ "$(cut -f1,2 <<< "$output")" = "$(printf '%s\t%s\n' boot '1. Boot a snapshot' \
        rollback '2. Roll back to a snapshot' chroot '3. Chroot into the system' reboot '4. Reboot')" ]
    while IFS=$'\t' read -r _ _ description; do
        [ -n "$description" ]
    done <<< "$output"
}

@test "menu: booting a snapshot keeps no change to / but /home is the current one" {
    local description
    description=$(menu_entries | sed -n 's/^boot\t[^\t]*\t//p')
    [[ $description == *'Changes to / are gone at the next boot. /home stays the current one.'* ]]
    [[ $description != *'without changing the installed system'* ]]
}

@test "menu_once: each entry runs its action" {
    local action
    fake_actions
    for action in boot rollback chroot reboot; do
        answer_fzf "^$action"$'\t'
        menu_once
    done
    [ "$(grep -v '^fzf' "$CALLS")" = "$(printf '%s\n' menu_boot menu_rollback chroot_system menu_reboot)" ]
    called "^fzf .*--with-nth=2 "
}

@test "menu_once: Esc shows the menu again" {
    fake_actions
    answer_fzf ESC
    run menu_once
    [ "$status" -eq 0 ]
    run ! called '^menu_|^chroot_'
}

@test "run_menu: goes on after a failed action, keyboard signals do not end it" {
    fake_menu_once
    run run_menu
    [ "$status" -eq 7 ]
    [ "$(grep -c once "$CALLS")" -eq 3 ]
    grep -q "trap -- ':' SIGINT" "$FAKE/traps"
    grep -q "trap -- ':' SIGQUIT" "$FAKE/traps"
    grep -q "trap -- '' SIGTSTP" "$FAKE/traps"
}

@test "warn_hibernated: nothing to show unless a hibernated system waits to resume" {
    warn_hibernated
    run ! called '^fzf'
}

@test "warn_hibernated: goes to the menu only when chosen, Esc shows the warning again" {
    fake_hibernated
    answer_fzf ESC '^Continue'
    run warn_hibernated
    [ "$status" -eq 0 ]
    [ "$(grep -c '^fzf .*--header=A hibernated system waits to resume' "$CALLS")" -eq 2 ]
    [ "$(tail -n 2 "$FAKE/fzf-input")" = "$(printf '%s\n' 'Reboot' 'Continue to the menu')" ]
}

@test "warn_hibernated: Reboot reboots, a failed one shows the warning again" {
    fake_hibernated
    fake_reboot
    touch "$FAKE/reboot-fails"
    answer_fzf '^Reboot' '^Back' '^Continue'
    run warn_hibernated
    [ "$status" -eq 0 ]
    called '^systemctl reboot$'
    [ "$(grep -c '^fzf .*--header=A hibernated system waits to resume' "$CALLS")" -eq 2 ]
}

@test "run_menu: the warning about a hibernated system comes once, before the menu" {
    fake_hibernated
    fake_menu_once
    answer_fzf '^Continue'
    run run_menu
    [ "$status" -eq 7 ]
    [ "$(grep -cv '^fzf-text' "$CALLS")" -eq 4 ]
    head -n 1 "$CALLS" | grep -q '^fzf .*--header=A hibernated system waits to resume'
}

@test "menu_boot: a snapshot, then one of its kernels, then boot_snapshot" {
    fake_snapshot_actions
    fake_kernel 5 6.12.60-1-lts linux-lts
    answer_fzf $'^5\t' $'^6\\.12\\.60-1-lts\t'
    run menu_boot
    [ "$status" -eq 0 ]
    called '^fzf .*--header=Choose a snapshot to boot'
    called '^fzf .*--header=Choose a kernel of snapshot #5'
    # The kernels with their versions, the newest first
    [ "$(tail -n 2 "$FAKE/fzf-input")" = "$(printf '%s\t%s\n' 7.3.6-arch1-2 'linux 7.3.6-arch1-2' \
        6.12.60-1-lts 'linux-lts 6.12.60-1-lts')" ]
    called '^boot_snapshot 5 6.12.60-1-lts$'
}

@test "menu_boot: Esc in either picker boots nothing" {
    fake_snapshot_actions
    answer_fzf ESC
    run menu_boot
    [ "$status" -eq 0 ]
    answer_fzf $'^3\t' ESC
    run menu_boot
    [ "$status" -eq 0 ]
    called '^fzf .*--header=Choose a kernel of snapshot #3'
    run ! called '^boot_snapshot'
}

@test "menu_rollback: rollback_snapshot with the chosen snapshot" {
    fake_snapshot_actions
    answer_fzf $'^2\t'
    run menu_rollback
    [ "$status" -eq 0 ]
    called '^fzf .*--header=Choose a snapshot to roll back to'
    called '^rollback_snapshot 2$'
    answer_fzf ESC
    : > "$CALLS"
    run menu_rollback
    run ! called '^rollback_snapshot'
}

@test "choose_snapshot: the list shows number, date and description, the pane type and kernels" {
    run choose_snapshot 'Choose a snapshot to boot'
    [ "$status" -eq 0 ]
    [ "$output" = 5 ]
    [ "$(cat "$FAKE/fzf-input")" = "$(snapshot_entries)" ]
    called '^fzf .*--delimiter=\\t --with-nth=2 --exact '
    grep -qF -- '--preview=printf "Type: %s\nDescription: %s\nKernels: %s\n" {3} {4} {5}' "$CALLS"
}

@test "choose_snapshot: a message instead of an empty list" {
    rm -r "$SYSROOT/.snapshots"
    run choose_snapshot 'Choose a snapshot to boot'
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    called '^fzf .*--header=No snapshot with a kernel found'
    run ! called '^fzf .*--header=Choose'
}

@test "menu_rollback: the picker reads the root at /sysroot anew each time" {
    fake_snapshot_actions
    menu_rollback
    called '^rollback_snapshot 5$'
    # A rollback mounts the restored root at /sysroot, with other snapshots
    mv "$SYSROOT/.snapshots/5" "$SYSROOT/.snapshots/6"
    : > "$FAKE/fzf-input"
    menu_rollback
    called '^rollback_snapshot 6$'
    run ! grep -q $'^5\t' "$FAKE/fzf-input"
}

@test "menu_fzf: Shift+PgUp and Shift+PgDn scroll the text panes, as Shift+Up and Shift+Down" {
    show_message 'Something failed' 'the details'
    called '^fzf .*--bind=shift-page-up:preview-page-up,shift-page-down:preview-page-down'
}

@test "show_message: the line, the text in a pane below, back to the menu" {
    show_message 'Something failed' 'the details'
    called '^fzf .*--header=Something failed --disabled --prompt= --preview-window=down,65%,noinfo'
    called '^fzf-text the details$'
    [ "$(cat "$FAKE/fzf-input")" = 'Back to the menu' ]
}

@test "choose_message: the choices, prints the chosen one, fails on Esc" {
    answer_fzf '^Start'
    [ "$(choose_message 'Some fstab entries were not mounted' '' 'Back to the menu' 'Start the chroot')" = \
        'Start the chroot' ]
    [ "$(cat "$FAKE/fzf-input")" = "$(printf '%s\n' 'Back to the menu' 'Start the chroot')" ]
    run ! called '^fzf .*--header=Some fstab.*--preview'
    answer_fzf ESC
    run choose_message 'Some fstab entries were not mounted' '' 'Back to the menu' 'Start the chroot'
    [ "$status" -ne 0 ]
    [ -z "$output" ]
}

@test "menu_reboot: reboots and waits for it, the menu does not end" {
    fake_reboot
    run menu_reboot
    [ "$(cat "$CALLS")" = "$(printf '%s\n' 'systemctl reboot' 'sleep infinity')" ]
}

@test "menu_reboot: a failed reboot is shown, then the menu again" {
    fake_reboot
    touch "$FAKE/reboot-fails"
    run menu_reboot
    [ "$status" -eq 1 ]
    called '^fzf .*--header=The reboot failed'
    called '^fzf-text Failed to reboot$'
    run ! called '^sleep'
}
