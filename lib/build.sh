# Build of the recovery image: kernel, mkinitcpio, the packages it is made
# of and when to build it again.
# shellcheck shell=bash

# Create the state directory: a subvolume on Btrfs (tmpfiles.d), so
# snapshots of the root leave the image out. A snapshot restored without the
# subvolume has an empty placeholder there (inode 2) that takes no files.
prepare_state_dir() {
    if [[ -d $STATE_DIR && $(stat -c %i "$STATE_DIR") == 2 &&
          $(stat -f -c %T "$STATE_DIR") == btrfs ]]; then
        rmdir "$STATE_DIR" || return 1
    fi
    [[ -d $STATE_DIR ]] || systemd-tmpfiles --create "$PKGNAME.conf" >/dev/null 2>&1 || :
    mkdir -p "$STATE_DIR"
}

# Serialize builds: a manual rebuild may run while pacman runs the hook. A
# second call keeps the lock of the first.
lock_state_dir() {
    [[ -z ${STATE_LOCK-} ]] || return 0
    exec {STATE_LOCK}< "$STATE_DIR" && flock "$STATE_LOCK"
}

# A fresh directory for the files of this run, removed at exit. The lock
# makes leftovers of an interrupted run safe to remove.
new_workdir() {
    rm -rf "$STATE_DIR"/.work.*
    WORK=$(mktemp -d "$STATE_DIR/.work.XXXXXX") || return 1
    # shellcheck disable=SC2064
    trap "rm -rf '$WORK'" EXIT
}

# True when a package owns the vmlinuz of kernel $1. kernel-modules-hook
# copies the running kernel's directory back after an update removed it,
# with files no package owns.
kernel_installed() {
    [[ -f $MODULES_DIR/$1/vmlinuz ]] && pacman -Qqo "$MODULES_DIR/$1/vmlinuz" >/dev/null 2>&1
}

# Kernel version to build with: the running kernel, it has booted this
# machine. In the chroot of a new installation (pacstrap, arch-chroot) the
# only installed kernel.
pick_kernel() {
    local kver file
    local -a kernels=()
    kver=$(uname -r)
    if kernel_installed "$kver"; then
        printf '%s\n' "$kver"
        return 0
    fi
    in_chroot || return 1
    for file in "$MODULES_DIR"/*/vmlinuz; do
        kver=${file%/vmlinuz}
        kver=${kver##*/}
        ! kernel_installed "$kver" || kernels+=("$kver")
    done
    (( ${#kernels[@]} == 1 )) || return 1
    printf '%s\n' "${kernels[0]}"
}

# Build the image with kernel $1 into the file $2. --nopost: the system's
# post hooks (sbctl's, the user's) are meant for the system's own images.
# From /: mkinitcpio's add_symlink resolves relative targets against the
# working directory.
build_image() {
    local kver=$1 out=$2
    local -a dirs=(-D "$PKGLIB/initcpio")
    [[ ! -d /etc/initcpio ]] || dirs+=(-D /etc/initcpio)
    dirs+=(-D /usr/lib/initcpio)
    (cd / && mkinitcpio -c "$PKGLIB/initcpio/mkinitcpio.conf" --nopost "${dirs[@]}" -k "$kver" \
        --kernelimage "$MODULES_DIR/$kver/vmlinuz" --cmdline "$PKGLIB/initcpio/cmdline" \
        --osrelease "$PKGLIB/image/usr/lib/os-release" -U "$out")
}

# The packages that own files in the image $1, one per line
image_inputs() {
    local files
    files=$(lsinitcpio "$1") && [[ -n $files ]] || return 1
    # Files and symlinks only: lsinitcpio ends directories with a slash
    sed -n 's|^\([^/].*[^/]\)$|/\1|p' <<< "$files" |
        { xargs -r -d '\n' pacman -Qqo 2>/dev/null || :; } | sort -u
}

# Why the image needs a build, given the packages of the transaction as
# arguments. Prints nothing when it is up to date.
build_reason() {
    local pkg esp
    if [[ ! -f $STATE_DIR/$IMAGE_FILE || ! -f $STATE_DIR/inputs ]]; then
        echo "no image yet"
    elif [[ -f $STATE_DIR/pending ]]; then
        echo "a build is pending"
    elif esp=$(find_esp) && [[ ! -f $esp/$ESP_IMAGE ]]; then
        echo "$esp/$ESP_IMAGE is missing"
    else
        for pkg; do
            if [[ $pkg == "$PKGNAME" || $pkg == mkinitcpio ]] ||
                grep -qxF -- "$pkg" "$STATE_DIR/inputs"; then
                echo "$pkg changed"
                return
            fi
        done
    fi
}
