# The desktop notification of a booted snapshot that offers the rollback to
# it. Runs in the user's desktop session, started by XDG autostart.
# shellcheck shell=bash

# The terminals the rollback can run in, in the order tried, each with the
# arguments that run a command in a new window: the user's default terminal
# (xdg-terminal-exec), those of GNOME, KDE, Xfce and archinstall's other
# desktop profiles, then others. xfce4-terminal's -e takes one argument, -x
# the rest. terminology's -e takes the command as one line for the user's
# shell (see run_in_terminal).
terminal_commands() {
    printf '%s\n' \
        'xdg-terminal-exec' \
        'kgx --' \
        'ptyxis --' \
        'gnome-terminal --wait --' \
        'konsole -e' \
        'xfce4-terminal --disable-server -x' \
        'mate-terminal -x' \
        'qterminal -e' \
        'cosmic-term -e' \
        'deepin-terminal -e' \
        'terminology -e' \
        'lxterminal -e' \
        'alacritty -e' \
        'foot' \
        'ghostty -e' \
        'kitty' \
        'wezterm start --always-new-process' \
        'rio -e' \
        'terminator -x' \
        'st -e' \
        'xterm -e'
}

# The line of terminal_commands for the first terminal that is installed and
# can open a window in this session: foot only on Wayland, st and xterm only
# on X11
choose_terminal() {
    local line name
    while IFS= read -r line; do
        name=${line%% *}
        command -v "$name" >/dev/null || continue
        case $name in
            foot) [[ -n ${WAYLAND_DISPLAY-} ]] || continue ;;
            st | xterm) [[ -n ${DISPLAY-} ]] || continue ;;
        esac
        printf '%s\n' "$line"
        return 0
    done < <(terminal_commands)
    return 1
}

# The command that runs a program as root in this session: run0 (systemd
# 256 and later), else the first of sudo and pkexec that is installed, else su
root_command() {
    local cmd
    for cmd in run0 sudo pkexec; do
        if command -v "$cmd" >/dev/null; then
            printf '%s\n' "$cmd"
            return
        fi
    done
    echo 'su -c'
}

# The shell script that the terminal runs: the recovery's rollback as root,
# then it waits for Enter. Whether the window closes then is the terminal's
# choice (gnome-console and deepin-terminal keep it).
rollback_script() {
    local root opts=''
    root=$(root_command)
    # The unit's name is what run0's password dialog shows
    [[ $root != run0 ]] || opts=' --background= --unit=arch-recovery-rollback'
    cat <<EOF
echo 'Rolling back needs root: ${root%% *} asks for a password.'
$root$opts $(printf '%q' "$OVERLAY_LIB/rollback")
printf '\n%s' 'Press Enter to finish. '
read -r _
EOF
}

# How long the notifier waits for the session's notification server, in
# seconds
NOTIFY_WAIT=60

# Wait at most $1 seconds until the session's notification server owns its
# bus name. GNOME starts the autostart entries before its server. D-Bus starts
# a server that it can activate (Xfce's). gdbus is part of GLib, a dependency
# of libnotify.
wait_notification_server() {
    gdbus wait --session --timeout "$1" --activate org.freedesktop.Notifications
}

# Ask in a notification whether to roll back to the booted snapshot number
# $1 (empty when unknown). Prints rollback when chosen.
ask_rollback() {
    notify-send --app-name="$LABEL" --icon=document-revert --urgency=critical --expire-time=0 \
        --action=rollback='Roll back to this snapshot' \
        "Snapshot ${1:+#$1 }is running" \
        'Changes to the system last until the next boot. Roll back to keep this snapshot as the installed system.'
}

# The notification for a session without a terminal (archinstall's
# KDE Plasma profile has none)
notify_no_terminal() {
    notify-send --app-name="$LABEL" --icon=document-revert --urgency=critical --expire-time=0 \
        'No terminal found for the rollback' \
        "Switch to a text console with Ctrl+Alt+F3, log in and run: $(root_command) $OVERLAY_LIB/rollback"
}

# Run the rollback script with bash in the terminal of the terminal_commands
# line $1. terminology joins the arguments of -e into one command line for
# the user's shell, so it gets that line, quoted as any POSIX shell and fish
# read it.
run_in_terminal() {
    local script
    local -a terminal
    read -ra terminal <<< "$1"
    script=$(rollback_script)
    if [[ ${terminal[0]} == terminology ]]; then
        "${terminal[@]}" "bash -c '${script//\'/\'\\\'\'}'"
    else
        "${terminal[@]}" bash -c "$script"
    fi
}

# Offer the rollback once the session's notification server is there. When
# chosen, run it in a terminal. Without libnotify (optional) nothing happens.
run_notifier() {
    local num answer line
    command -v notify-send >/dev/null || return 0
    if ! wait_notification_server "$NOTIFY_WAIT"; then
        err "no notification server in this session after $NOTIFY_WAIT s"
        return 0
    fi
    num=$(cmdline_snapshot "$(< "$PROC_CMDLINE")") || num=''
    num=${num#*$'\t'}
    answer=$(ask_rollback "$num") && [[ $answer == rollback ]] || return 0
    if ! line=$(choose_terminal); then
        notify_no_terminal
        return 0
    fi
    run_in_terminal "$line"
}
