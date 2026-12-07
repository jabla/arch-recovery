#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
}

# The functions of lib/*.sh that the last line of the script $1 (its main
# call) reaches but that the lib files it sources lack, one per line: a walk
# over the function bodies, in a shell with only those lib files
unsourced_functions() {
    local script=$1 start
    local -a libs names
    start=$(tail -n 1 "$script")
    mapfile -t libs < <(sed -nE "s|^\. /usr(/local)?/lib/arch-recovery/(lib/[a-z]+\.sh)$|$REPO/\2|p" "$script")
    mapfile -t names < <(grep -ohE '^[a-z_][a-z0-9_]*\(\)' "$REPO"/lib/*.sh | tr -d '()')
    # shellcheck disable=SC2016 # expanded by the inner bash
    bash -c '
        start=$1 n=$2
        shift 2
        declare -A lib=() seen=()
        for name in "${@:1:n}"; do lib[$name]=1; done
        for f in "${@:n+1}"; do . "$f"; done
        queue=("$start")
        while (( ${#queue[@]} )); do
            fn=${queue[0]}
            queue=("${queue[@]:1}")
            [[ -z ${seen[$fn]-} ]] || continue
            seen[$fn]=1
            if ! declare -F "$fn" > /dev/null; then
                echo "$fn"
                continue
            fi
            for word in $(declare -f "$fn" | tail -n +2 | grep -oE "[a-z_][a-z0-9_]*" | sort -u); do
                [[ -z ${lib[$word]-} ]] || queue+=("$word")
            done
        done
    ' _ "${start%% *}" "${#names[@]}" "${names[@]}" "${libs[@]}"
}

@test "os-release: the recovery's name and a sort key after the system's images" {
    local osrel=$REPO/image/usr/lib/os-release image_id
    [ "$(env_value "$osrel" PRETTY_NAME)" = "Arch Linux Recovery" ]
    [ "$(env_value "$osrel" ID)" = arch ]
    image_id=$(env_value "$osrel" IMAGE_ID)
    [ "$image_id" = arch-recovery ]
    # systemd-boot sorts by IMAGE_ID (else ID) with strcmp, the first entry
    # is the default when loader.conf names none
    [[ arch < $image_id ]]
}

@test "PKGBUILD: the description has the chroot go into the system, not a snapshot" {
    local pkgdesc
    pkgdesc=$(. "$REPO/PKGBUILD" && echo "$pkgdesc")
    [[ $pkgdesc == *"or chroot into the system" ]]
}

@test "firmware entry label" {
    [ "$LABEL" = "Arch Linux Recovery" ]
}

@test "the man page describes each command of arch-recovery" {
    local cmd
    local -a cmds
    mapfile -t cmds < <(sed -n '/^main() {/,/^    esac/p' "$REPO/lib/host.sh" |
        sed -nE 's/^ +([a-z-][^)]*)\).*/\1/p' | tr -d ' ' | tr '|' '\n')
    (( ${#cmds[@]} > 3 ))
    for cmd in "${cmds[@]}"; do
        if ! grep -qF -- "*$cmd*" "$REPO/man/arch-recovery.8.scd"; then
            echo "the man page lacks $cmd"
            return 1
        fi
    done
}

@test "initrd.target is the recovery's target" {
    [ "$(readlink "$REPO/image/usr/lib/systemd/system/initrd.target")" = arch-recovery.target ]
    grep -qx 'Requires=arch-recovery.service' "$REPO/image/usr/lib/systemd/system/arch-recovery.target"
}

@test "the recovery service starts the bootstrap, bootstrap and menu are executable" {
    local unit=$REPO/image/usr/lib/systemd/system/arch-recovery.service
    grep -qx 'ExecStart=/usr/lib/arch-recovery/bootstrap' "$unit"
    [ -x "$REPO/image/usr/lib/arch-recovery/bootstrap" ]
    [ -x "$REPO/image/usr/lib/arch-recovery/menu" ]
}

@test "each lib function is defined once" {
    [ -z "$(grep -ohE '^[a-z_][a-z0-9_]*\(\)' "$REPO"/lib/*.sh | sort | uniq -d)" ]
}

@test "the host command and the image's scripts source the lib files of all they call" {
    local script missing
    for script in "$REPO"/bin/arch-recovery "$REPO"/image/usr/lib/arch-recovery/*; do
        missing=$(unsourced_functions "$script")
        if [[ -n $missing ]]; then
            echo "${script#"$REPO"/} lacks the lib files of: ${missing//$'\n'/ }"
            return 1
        fi
    done
}

@test "rollback and notifier source the lib files beside them in a booted snapshot's overlay" {
    local f line n
    for f in rollback notifier; do
        [ -x "$REPO/image/usr/lib/arch-recovery/$f" ]
        n=0
        while IFS= read -r line; do
            [[ $line == ". $OVERLAY_LIB/lib/"*.sh ]]
            [ -f "$REPO/lib/${line##*/}" ]
            n=$((n + 1))
        done < <(grep '^\. ' "$REPO/image/usr/lib/arch-recovery/$f")
        (( n > 0 ))
    done
}

@test "pacman hook: update after every install and upgrade, with the package names" {
    local hook=$REPO/libalpm/hooks/95-arch-recovery.hook
    grep -qx 'Operation = Install' "$hook"
    grep -qx 'Operation = Upgrade' "$hook"
    grep -qx 'Target = \*' "$hook"
    grep -qx 'When = PostTransaction' "$hook"
    grep -qx 'Exec = /usr/bin/arch-recovery hook-update' "$hook"
    grep -qx 'NeedsTargets' "$hook"
}

@test "pacman hook: removal before the package goes" {
    local hook=$REPO/libalpm/hooks/60-arch-recovery-remove.hook
    grep -qx 'Operation = Remove' "$hook"
    grep -qx 'Target = arch-recovery' "$hook"
    grep -qx 'When = PreTransaction' "$hook"
    grep -qx 'Exec = /usr/bin/arch-recovery hook-remove' "$hook"
}

@test "the state directory is a subvolume outside the root's snapshots" {
    grep -qx 'v /var/lib/arch-recovery 0755 root root -' "$REPO/tmpfiles.d/arch-recovery.conf"
    [ "$(. "$REPO/lib/common.sh"; echo "$STATE_DIR")" = /var/lib/arch-recovery ]
}

@test "the image's mkinitcpio config: systemd initrd with the recovery hook, zstd" {
    local conf=$REPO/initcpio/mkinitcpio.conf
    grep -qx 'HOOKS=(systemd sd-vconsole sd-encrypt arch-recovery)' "$conf"
    grep -qx 'COMPRESSION="zstd"' "$conf"
}
