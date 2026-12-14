#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    PROC_CMDLINE=$FAKE/proc-cmdline
    echo 'zswap.enabled=0 root=UUID=1111 rootflags=subvol=/@/.snapshots/5/snapshot ro noresume' \
        > "$PROC_CMDLINE"
    BIN=$FAKE/bin
    mkdir -p "$BIN"
    ln -s "$(command -v cat)" "$BIN/cat"
    fake_notify_send
    fake_gdbus
    # The Wayland session of archinstall's KDE Plasma profile
    WAYLAND_DISPLAY=$(env_value "$FIXTURES/ai45-plasma/session-environ-plasmashell.txt" WAYLAND_DISPLAY)
    DISPLAY=$(env_value "$FIXTURES/ai45-plasma/session-environ-plasmashell.txt" DISPLAY)
    export WAYLAND_DISPLAY DISPLAY
}

# notify-send of libnotify 0.8.9: logs its arguments, rejects an option its
# recorded help lacks, prints the action in $FAKE/answer
fake_notify_send() {
    cat > "$BIN/notify-send" <<'EOF'
#!/bin/bash
PATH=/usr/bin
printf 'notify-send' >> "$CALLS"
printf ' [%s]' "$@" >> "$CALLS"
printf '\n' >> "$CALLS"
for arg; do
    if [[ $arg == --* ]] && ! grep -q -- " ${arg%%=*}[=, ]" "$FIXTURES/ai45-plasma/notify-send-help.txt"; then
        echo "Unknown option $arg" >&2
        exit 1
    fi
done
cat "$FAKE/answer" 2>/dev/null
EOF
    chmod 755 "$BIN/notify-send"
}

# gdbus of GLib 2.90.2: logs its arguments, rejects an option its recorded
# help of wait lacks, exits with $FAKE/gdbus-status (default 0: the name has
# an owner)
fake_gdbus() {
    cat > "$BIN/gdbus" <<'EOF'
#!/bin/bash
PATH=/usr/bin
printf 'gdbus' >> "$CALLS"
printf ' [%s]' "$@" >> "$CALLS"
printf '\n' >> "$CALLS"
for arg; do
    if [[ $arg == --* ]] && ! grep -q -- " ${arg%%=*}[=, ]" "$FIXTURES/ai45-gnome/gdbus-wait-help.txt"; then
        echo "Unknown option $arg" >&2
        exit 1
    fi
done
exit "$(cat "$FAKE/gdbus-status" 2>/dev/null || echo 0)"
EOF
    chmod 755 "$BIN/gdbus"
}

# Installed terminals: each logs its arguments and keeps the script it runs
fake_terminals() {
    local name
    for name; do
        cat > "$BIN/$name" <<EOF
#!/bin/bash
printf '%s' "$name" >> "\$CALLS"
printf ' [%s]' "\$@" >> "\$CALLS"
printf '\n' >> "\$CALLS"
printf '%s\n' "\${!#}" > "\$FAKE/script"
EOF
        chmod 755 "$BIN/$name"
    done
}

@test "choose_terminal: the user's default terminal, then those of GNOME, KDE and Xfce, then others" {
    fake_terminals alacritty konsole
    [ "$(PATH=$BIN choose_terminal)" = 'konsole -e' ]
    fake_terminals xfce4-terminal
    [ "$(PATH=$BIN choose_terminal)" = 'konsole -e' ]
    fake_terminals xdg-terminal-exec
    [ "$(PATH=$BIN choose_terminal)" = 'xdg-terminal-exec' ]
}

@test "choose_terminal: foot only on Wayland, st and xterm only on X11, none fails" {
    fake_terminals foot st
    [ "$(PATH=$BIN choose_terminal)" = 'foot' ]
    [ "$(WAYLAND_DISPLAY='' PATH=$BIN choose_terminal)" = 'st -e' ]
    rm "$BIN/st"
    fake_terminals xterm
    [ "$(WAYLAND_DISPLAY='' PATH=$BIN choose_terminal)" = 'xterm -e' ]
    WAYLAND_DISPLAY='' DISPLAY='' PATH=$BIN run choose_terminal
    [ "$status" -eq 1 ]
    rm "$BIN/foot" "$BIN/xterm"
    PATH=$BIN run choose_terminal
    [ "$status" -eq 1 ]
}

@test "choose_terminal: the terminals of archinstall's MATE, Budgie, LXQt, Cosmic, Deepin and Enlightenment profiles" {
    local name opt
    for name in mate-terminal qterminal cosmic-term deepin-terminal terminology lxterminal; do
        rm -f "$BIN"/{mate-terminal,qterminal,cosmic-term,deepin-terminal,terminology,lxterminal}
        fake_terminals "$name"
        opt=-e
        [[ $name != mate-terminal ]] || opt=-x
        [ "$(PATH=$BIN choose_terminal)" = "$name $opt" ]
    done
}

@test "terminal_commands: the rest of the arguments is the command for every terminal" {
    run terminal_commands
    # xfce4-terminal's -e takes a single argument, ptyxis has no -e
    grep -qx 'xfce4-terminal --disable-server -x' <<< "$output"
    grep -qx 'ptyxis --' <<< "$output"
    grep -qx 'kgx --' <<< "$output"
    grep -qx 'konsole -e' <<< "$output"
    run ! grep -E -- '^(xfce4-terminal|ptyxis|kgx) .*-e$' <<< "$output"
    # mate-terminal's -e takes a single argument, -x the rest. The help texts
    # of qterminal and lxterminal show one argument for -e. Their code takes
    # the rest.
    run terminal_commands
    for line in 'mate-terminal -x' 'qterminal -e' 'cosmic-term -e' 'deepin-terminal -e' \
        'terminology -e' 'lxterminal -e' 'st -e'; do
        grep -qxF "$line" <<< "$output"
    done
}

@test "run_in_terminal: the script as one argument of bash -c, for terminology as one line for the user's shell" {
    local line
    fake_terminals mate-terminal terminology
    PATH=$BIN run_in_terminal 'mate-terminal -x'
    [ "$(cat "$FAKE/script")" = "$(PATH=$BIN rollback_script)" ]
    called '^mate-terminal \[-x\] \[bash\] \[-c\] \[echo '
    PATH=$BIN run_in_terminal 'terminology -e'
    line=$(cat "$FAKE/script")
    called "^terminology \[-e\] \[bash -c 'echo '"
    # A POSIX shell reads that line as bash -c with the script
    # shellcheck disable=SC2016 # expanded by the fake
    printf '#!/bin/bash\n[[ $1 == -c ]] && printf %%s "$2" > "$FAKE/bash-script"\n' > "$BIN/bash"
    chmod 755 "$BIN/bash"
    PATH=$BIN /bin/sh -c "$line"
    [ "$(cat "$FAKE/bash-script")" = "$(PATH=$BIN rollback_script)" ]
}

# Installed commands that run a program as root: each logs its arguments
fake_root_commands() {
    local name
    for name; do
        # shellcheck disable=SC2016 # expanded by the fake
        printf '#!/bin/bash\necho "%s $*" >> "$CALLS"\n' "$name" > "$BIN/$name"
        chmod 755 "$BIN/$name"
    done
}

@test "rollback_script: run0 runs the recovery's rollback, the window waits for Enter" {
    local timeout_bin sleep_bin script
    fake_root_commands run0 sudo
    script=$(PATH=$BIN rollback_script)
    PATH=$BIN run "$BASH" -c "$script" <<< ''
    [ "$status" -eq 0 ]
    called '^run0 --background= --unit=arch-recovery-rollback /usr/local/lib/arch-recovery/rollback$'
    [[ $output == *'Rolling back needs root: run0 asks for a password.'* ]]
    [[ $output == *'Press Enter to finish.'* ]]
    # No promise to close the window: gnome-console keeps it
    [[ $output != *close* ]]
    # Without Enter the window stays
    timeout_bin=$(command -v timeout)
    sleep_bin=$(command -v sleep)
    PATH=$BIN run "$timeout_bin" 1 "$BASH" -c "$script" < <("$sleep_bin" 5)
    [ "$status" -eq 124 ]
}

@test "root_command: run0, else sudo, else pkexec, else su (systemd before 256 has no run0)" {
    [ "$(PATH=$BIN root_command)" = 'su -c' ]
    fake_root_commands pkexec
    [ "$(PATH=$BIN root_command)" = pkexec ]
    fake_root_commands sudo
    [ "$(PATH=$BIN root_command)" = sudo ]
    fake_root_commands run0
    [ "$(PATH=$BIN root_command)" = run0 ]
}

@test "rollback_script: sudo or su without run0, named by the text without a terminal" {
    local script name
    fake_root_commands sudo
    script=$(PATH=$BIN rollback_script)
    PATH=$BIN run "$BASH" -c "$script" <<< ''
    called '^sudo /usr/local/lib/arch-recovery/rollback$'
    [[ $output == *'Rolling back needs root: sudo asks for a password.'* ]]
    rm "$BIN/sudo"
    grep -qx 'su -c /usr/local/lib/arch-recovery/rollback' <<< "$(PATH=$BIN rollback_script)"
    while read -r name; do
        fake_terminals "${name##*/}"
    done < "$FIXTURES/ai45-plasma/terminals.txt"
    fake_root_commands sudo
    echo rollback > "$FAKE/answer"
    PATH=$BIN run run_notifier
    called '^notify-send .*\[No terminal found for the rollback\] \[Switch to a text console with Ctrl\+Alt\+F3, log in and run: sudo /usr/local/lib/arch-recovery/rollback\]$'
}

@test "run_notifier: without notify-send (libnotify is optional) nothing happens" {
    rm "$BIN/notify-send"
    fake_terminals konsole
    PATH=$BIN run run_notifier
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ ! -s "$CALLS" ]
}

@test "run_notifier: Roll back runs the rollback in a terminal" {
    fake_terminals konsole
    echo rollback > "$FAKE/answer"
    PATH=$BIN run run_notifier
    [ "$status" -eq 0 ]
    called '^notify-send \[--app-name=Arch Linux Recovery\] .*\[--urgency=critical\] \[--expire-time=0\] \[--action=rollback=Roll back to this snapshot\] \[Snapshot #5 is running\]'
    called '^konsole \[-e\] \[bash\] \[-c\]'
    [ "$(cat "$FAKE/script")" = "$(PATH=$BIN rollback_script)" ]
}

@test "run_notifier: without a terminal (archinstall's Plasma) a notification names the command" {
    local name
    # The terminals of the recorded Plasma session, its systemd has run0
    while read -r name; do
        fake_terminals "${name##*/}"
    done < "$FIXTURES/ai45-plasma/terminals.txt"
    fake_root_commands run0
    echo rollback > "$FAKE/answer"
    PATH=$BIN run run_notifier
    [ "$status" -eq 0 ]
    [ "$(grep -c '^notify-send' "$CALLS")" -eq 2 ]
    called '^notify-send .*\[No terminal found for the rollback\] \[Switch to a text console with Ctrl\+Alt\+F3, log in and run: run0 /usr/local/lib/arch-recovery/rollback\]$'
}

@test "run_notifier: notify-send once the session's notification server owns its name" {
    fake_terminals konsole
    echo rollback > "$FAKE/answer"
    PATH=$BIN run run_notifier
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$CALLS")" = 'gdbus [wait] [--session] [--timeout] [60] [--activate] [org.freedesktop.Notifications]' ]
    [[ $(sed -n 2p "$CALLS") == 'notify-send '* ]]
    called '^konsole \[-e\] \[bash\] \[-c\]'
}

@test "run_notifier: without a notification server no notification, a line for the journal" {
    echo 1 > "$FAKE/gdbus-status"
    fake_terminals konsole
    PATH=$BIN run run_notifier
    [ "$status" -eq 0 ]
    [ "$output" = 'arch-recovery: no notification server in this session after 60 s' ]
    run ! called '^notify-send '
}

@test "run_notifier: no snapshot number when the command line names none" {
    echo 'root=UUID=1111 rootflags=subvol=/@ rw' > "$PROC_CMDLINE"
    PATH=$BIN run run_notifier
    called '^notify-send .*\[Snapshot is running\]'
}
