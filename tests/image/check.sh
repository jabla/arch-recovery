#!/bin/bash
# Check a recovery image built from the installed package: its contents and
# that systemd-boot keeps the system's own image as the default entry. Runs as
# root in a container with the package, linux and ttf-hack (a font the image
# must leave out) installed.
set -euo pipefail

# shellcheck source=lib/common.sh
. /usr/lib/arch-recovery/lib/common.sh
# shellcheck source=lib/build.sh
. /usr/lib/arch-recovery/lib/build.sh
# shellcheck source=lib/host.sh
. /usr/lib/arch-recovery/lib/host.sh

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
kernels=(/usr/lib/modules/*/vmlinuz)
kver=${kernels[0]%/vmlinuz}
kver=${kver##*/}
cd /
build_image "$kver" "$work/recovery.efi" || fail "the build failed"
image_inputs "$work/recovery.efi" > "$work/inputs" || fail "no inputs"
mkdir "$work/root"
cd "$work/root"
lsinitcpio -x "$work/recovery.efi"

# Users and groups: root from the systemd hook, dbus for the system bus
grep -q '^root:' etc/passwd || fail "no root in /etc/passwd"
grep -q '^dbus:' etc/passwd || fail "no dbus in /etc/passwd"
grep -q '^dbus:' etc/group || fail "no dbus in /etc/group"

# Fonts: DejaVu only, fontconfig links resolve
[[ -s usr/share/fonts/TTF/DejaVuSansMono.ttf ]] || fail "no DejaVu Sans Mono"
if find usr/share/fonts -type f ! -name 'DejaVu*' | grep .; then
    fail "fonts other than DejaVu"
fi
if find -L etc/fonts/conf.d -type l | grep .; then
    fail "dangling fontconfig links"
fi

# os-release: the recovery's, also for systemd's initrd check
[[ $(readlink etc/os-release) == ../usr/lib/os-release ]] || fail "etc/os-release"
[[ $(readlink etc/initrd-release) == ../usr/lib/os-release ]] || fail "etc/initrd-release"
cmp usr/lib/os-release /usr/lib/arch-recovery/image/usr/lib/os-release || fail "usr/lib/os-release"

# Start-up: the recovery's target instead of switching root
[[ $(readlink usr/lib/systemd/system/initrd.target) == arch-recovery.target ]] ||
    fail "initrd.target is not the recovery's target"
for f in usr/lib/systemd/system/arch-recovery.service usr/lib/arch-recovery/lib/common.sh; do
    [[ -f $f ]] || fail "no $f"
done
for f in usr/lib/arch-recovery/{bootstrap,menu} \
    usr/bin/{bash,btrfs,cryptsetup,fzf,kexec,kmscon,systemctl,systemd-nspawn}; do
    [[ -x $f ]] || fail "no $f"
done

# Menu, snapshot picker and chroot: their functions and the commands they run
for f in usr/lib/arch-recovery/lib/{menu,snapshots,chroot,boot,rollback}.sh; do
    [[ -f $f ]] || fail "no $f"
done
for f in usr/bin/{date,findmnt,fold,mount,readlink,sort,umount}; do
    [[ -x $f ]] || fail "no $f"
done
# The locale of /etc/locale.conf with its data: non-ASCII descriptions
grep -qx 'LANG=C.UTF-8' etc/locale.conf && [[ -f usr/lib/locale/C.utf8/LC_CTYPE ]] ||
    fail "no C.UTF-8 locale"

# Bootstrap: systemd's LUKS prompt and console keymap before it, udev's
# by-uuid links for root=, the keyboard layouts for kmscon with systemd's
# table for KEYMAP, no udev settle
for f in usr/lib/arch-recovery/lib/{bootstrap,cmdline,keyboard}.sh \
    usr/lib/systemd/system/systemd-ask-password-console.path \
    usr/lib/udev/rules.d/{13-dm-disk,60-persistent-storage}.rules \
    usr/share/xkeyboard-config-2/symbols/de usr/share/systemd/kbd-model-map; do
    [[ -f $f ]] || fail "no $f"
done
for f in usr/lib/systemd/system-generators/systemd-cryptsetup-generator \
    usr/lib/systemd/{systemd-cryptsetup,systemd-vconsole-setup} usr/bin/{loadkeys,udevadm}; do
    [[ -x $f ]] || fail "no $f"
done
[[ -d sysroot ]] || fail "no /sysroot"
# The image's table gives KEYMAP=de-latin1 alone the German layout
# shellcheck source=lib/keyboard.sh
. /usr/lib/arch-recovery/lib/keyboard.sh
printf 'KEYMAP=de-latin1\n' > "$work/vconsole.conf"
[[ $(KBD_MODEL_MAP=usr/share/systemd/kbd-model-map xkb_layouts "$work/vconsole.conf") == de,us ]] ||
    fail "KEYMAP=de-latin1 does not give the layouts de,us"
[[ ! -e usr/lib/systemd/system/systemd-udev-settle.service ]] || fail "systemd-udev-settle.service"

# Booting a snapshot: the overlay hook for its mkinitcpio, the notifier,
# systemctl kexec and the commands of boot.sh
for f in usr/lib/arch-recovery/initcpio/{install,hooks}/arch-recovery-overlay \
    usr/lib/arch-recovery/lib/{inroot,notifier}.sh \
    usr/lib/systemd/system/{kexec.target,systemd-kexec.service}; do
    [[ -f $f ]] || fail "no $f"
done
for f in usr/lib/arch-recovery/notifier usr/bin/{awk,chroot,env,mktemp,mountpoint,tail,tr}; do
    [[ -x $f ]] || fail "no $f"
done
# The overlay hook in the initramfs of the installed mkinitcpio, as the
# recovery builds it for a snapshot: busybox init (archinstall's HOOKS) and
# systemd without the base hook
hookdir=$work/overlay-hook
mkdir -p "$hookdir/arch-recovery/overlay/etc"
cp -r /usr/lib/arch-recovery/initcpio/{install,hooks} "$hookdir/"
echo 'the overlay fstab' > "$hookdir/arch-recovery/overlay/etc/fstab"
for hooks in 'base udev autodetect microcode modconf kms keyboard keymap consolefont block filesystems fsck' \
    'systemd autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck'; do
    printf 'HOOKS=(%s)\n' "$hooks" > "$work/snapshot.conf"
    mkinitcpio -c "$work/snapshot.conf" --nopost -k "$kver" -g "$work/snapshot.img" \
        -A arch-recovery-overlay -D "$hookdir" -D /usr/lib/initcpio > "$work/snapshot.log" 2>&1 ||
        fail "the overlay hook failed with HOOKS=($hooks): $(grep -E 'ERROR' "$work/snapshot.log")"
    lsinitcpio "$work/snapshot.img" > "$work/snapshot.list"
    for f in hooks/arch-recovery-overlay arch-recovery/overlay/etc/fstab; do
        grep -qx "$f" "$work/snapshot.list" || fail "no $f with HOOKS=($hooks)"
    done
    grep -q '/overlay\.ko' "$work/snapshot.list" || fail "no overlay module with HOOKS=($hooks)"
    if [[ $hooks == systemd* ]]; then
        for f in usr/lib/systemd/system/arch-recovery-overlay.service \
            usr/lib/systemd/system/initrd-root-fs.target.wants/arch-recovery-overlay.service \
            usr/bin/{bash,cp,mkdir,rm,mount,umount}; do
            grep -qx "$f" "$work/snapshot.list" || fail "no $f with HOOKS=($hooks)"
        done
    else
        lsinitcpio -a "$work/snapshot.img" > "$work/snapshot.analysis" 2>/dev/null || :
        grep -A1 '^==> Late hook run order' "$work/snapshot.analysis" > "$work/snapshot.late" || :
        grep -qw arch-recovery-overlay "$work/snapshot.late" ||
            fail "the overlay hook is no late hook with HOOKS=($hooks)"
    fi
done

# Rollback: the entry point for booted snapshots, the functions and the
# commands of the rollback
for f in usr/lib/arch-recovery/lib/{esp,secureboot}.sh; do
    [[ -f $f ]] || fail "no $f"
done
for f in usr/lib/arch-recovery/rollback \
    usr/bin/{chmod,chown,chroot,cmp,cp,find,flock,mktemp,mountpoint,mv,stat,sync,tee}; do
    [[ -x $f ]] || fail "no $f"
done

# Modules for disks, file systems and LUKS, loadable or built in: also
# Renesas USB 3 cards and the disk controllers of Hyper-V, VMware and Xen
for m in btrfs dm-crypt nvme overlay vfat virtio_blk hv_storvsc vmw_pvscsi mptsas mptspi \
    xen-blkfront xhci-pci-renesas; do
    find usr/lib/modules -name "$m.ko*" | grep -q . ||
        grep -q "/$m.ko\$" "/usr/lib/modules/$kver/modules.builtin" || fail "no module $m"
done

# Inputs: the packages the image is made of, without other fonts
for p in linux systemd kmscon fzf ttf-dejavu; do
    grep -qx "$p" "$work/inputs" || fail "$p is not an input"
done
if grep -qx ttf-hack "$work/inputs"; then
    fail "ttf-hack is an input"
fi

# systemd-boot without a default in loader.conf (archinstall) boots the first
# entry: the system's own UKI must sort first. Its os-release as mkinitcpio
# writes it, with the kernel as VERSION_ID.
esp=$work/esp
mkdir -p "$esp/EFI/Linux" "$esp/loader"
printf 'timeout 3\n' > "$esp/loader/loader.conf"
cp "$work/recovery.efi" "$esp/EFI/Linux/arch-recovery.efi"
{ echo "VERSION_ID=$kver"; grep -v '^VERSION_ID=' /usr/lib/os-release; } > "$work/os-release"
ukify build --linux="/usr/lib/modules/$kver/vmlinuz" --uname="$kver" \
    --os-release=@"$work/os-release" --output="$esp/EFI/Linux/arch-linux.efi" >/dev/null
SYSTEMD_RELAX_ESP_CHECKS=1 bootctl --esp-path="$esp" --no-variables --no-pager list > "$work/list"
grep -A2 'title: Arch Linux (default)' "$work/list" | grep -q 'id: arch-linux.efi' ||
    fail "the system's image is not the default entry: $(grep -E 'title|id:' "$work/list")"
grep -A2 'title: Arch Linux Recovery' "$work/list" | grep -q 'id: arch-recovery.efi' ||
    fail "the recovery is not listed"
[[ -z $(SYSTEMD_RELAX_ESP_CHECKS=1 warn_default_entry "$esp" 2>&1) ]] ||
    fail "a default entry warning beside the system's image"

# A type #1 entry without sort-key instead of the system's image (archinstall
# without unified kernel images) sorts after the recovery: rebuild warns
rm "$esp/EFI/Linux/arch-linux.efi"
mkdir "$esp/loader/entries"
printf 'title Arch Linux\nlinux /vmlinuz-linux\n' > "$esp/loader/entries/2024-01-01_12-00-00_linux.conf"
SYSTEMD_RELAX_ESP_CHECKS=1 bootctl --esp-path="$esp" --no-variables --no-pager list > "$work/list"
grep -A2 'title: Arch Linux Recovery (default)' "$work/list" | grep -q 'id: arch-recovery.efi' ||
    fail "the recovery is not the default before a type #1 entry: $(grep -E 'title|id:' "$work/list")"
[[ $(SYSTEMD_RELAX_ESP_CHECKS=1 warn_default_entry "$esp" 2>&1) == *warning* ]] || fail "no default entry warning"

echo "image check passed: kernel $kver, $(du -h --apparent-size "$work/recovery.efi" | cut -f1)," \
    "$(wc -l < "$work/inputs") input packages"
