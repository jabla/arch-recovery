#!/usr/bin/env bats

load helpers

setup() {
    setup_lib
    fake_system
}

@test "prepare_state_dir: creates the state directory with systemd-tmpfiles" {
    prepare_state_dir
    [ -d "$STATE_DIR" ]
    called '^systemd-tmpfiles --create arch-recovery.conf$'
}

@test "prepare_state_dir: replaces the empty placeholder of a restored snapshot" {
    mkdir -p "$STATE_DIR" "$FAKE/bin"
    # stat of the placeholder: inode 2 on Btrfs
    # shellcheck disable=SC2016
    printf '#!/bin/bash\n[[ $1 == -f ]] && echo btrfs || echo 2\n' > "$FAKE/bin/stat"
    chmod +x "$FAKE/bin/stat"
    PATH=$FAKE/bin:$PATH prepare_state_dir
    [ -d "$STATE_DIR" ]
    called '^systemd-tmpfiles --create'
}

@test "prepare_state_dir: keeps an existing state directory" {
    mkdir -p "$STATE_DIR"
    touch "$STATE_DIR/pending"
    prepare_state_dir
    [ -f "$STATE_DIR/pending" ]
    run ! called systemd-tmpfiles
}

@test "pick_kernel: the running kernel" {
    [ "$(pick_kernel)" = 7.3.6-arch1-1 ]
}

@test "pick_kernel: fails when the running kernel is gone (update not booted yet)" {
    mv "$MODULES_DIR/7.3.6-arch1-1" "$MODULES_DIR/7.3.7-arch1-1"
    run ! pick_kernel
}

@test "pick_kernel: fails when no package owns the running kernel (kernel-modules-hook copied it back)" {
    sed -i '/vmlinuz/d' "$FAKE/owners"
    run ! pick_kernel
}

@test "pick_kernel: the only kernel in the chroot of a new installation" {
    echo 7.2.11-arch1-1 > "$FAKE/uname-r"
    touch "$FAKE/chroot"
    [ "$(pick_kernel)" = 7.3.6-arch1-1 ]
}

@test "pick_kernel: in a chroot, a kernel no package owns does not count" {
    echo 7.2.11-arch1-1 > "$FAKE/uname-r"
    touch "$FAKE/chroot"
    mkdir -p "$MODULES_DIR/7.3.5-arch1-1"
    touch "$MODULES_DIR/7.3.5-arch1-1/vmlinuz"
    [ "$(pick_kernel)" = 7.3.6-arch1-1 ]
}

@test "pick_kernel: none of several kernels in a chroot" {
    echo 7.2.11-arch1-1 > "$FAKE/uname-r"
    touch "$FAKE/chroot"
    fake_kernel 6.18.66-1-lts linux-lts
    run ! pick_kernel
}

@test "build_image: mkinitcpio with the image's config, kernel and os-release, without post hooks" {
    build_image 7.3.6-arch1-1 "$FAKE/out.efi"
    [ "$(cat "$FAKE/out.efi")" = "image with kernel 7.3.6-arch1-1" ]
    called "^mkinitcpio -c $REPO/initcpio/mkinitcpio.conf --nopost -D $REPO/initcpio (-D /etc/initcpio )?-D /usr/lib/initcpio -k 7.3.6-arch1-1 "
    called "--kernelimage $MODULES_DIR/7.3.6-arch1-1/vmlinuz --cmdline $REPO/initcpio/cmdline --osrelease $REPO/image/usr/lib/os-release -U $FAKE/out.efi\$"
}

@test "image_inputs: the owners of the image's files, not of its directories" {
    run image_inputs "$FAKE/image.efi"
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '%s\n' bash filesystem fzf kmscon systemd ttf-dejavu)" ]
    run ! called 'pacman .*/usr/ '
    run ! called 'pacman .*/usr/bin/ '
}

@test "image_inputs: fails on an empty listing" {
    : > "$FAKE/lsinitcpio"
    run ! image_inputs "$FAKE/image.efi"
}

@test "build_reason: no image yet" {
    [ "$(build_reason tree)" = "no image yet" ]
}

@test "build_reason: pending from an earlier transaction" {
    fake_installed
    touch "$STATE_DIR/pending"
    [ "$(build_reason tree)" = "a build is pending" ]
}

@test "build_reason: the image is missing from the ESP, unless no ESP is mounted" {
    fake_installed
    rm "$ESP/$ESP_IMAGE"
    [ "$(build_reason tree)" = "$ESP/$ESP_IMAGE is missing" ]
    rm "$FAKE/esp-mounted"
    [ -z "$(build_reason tree)" ]
}

@test "build_reason: an input package, this package or mkinitcpio changed" {
    fake_installed
    [ "$(build_reason tree fzf)" = "fzf changed" ]
    [ "$(build_reason arch-recovery)" = "arch-recovery changed" ]
    [ "$(build_reason mkinitcpio)" = "mkinitcpio changed" ]
}

@test "build_reason: nothing for packages the image is not made of" {
    fake_installed
    [ -z "$(build_reason tree htop)" ]
    [ -z "$(build_reason)" ]
}
