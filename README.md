# arch-recovery

![Arch Linux Recovery](docs/images/banner.png)

arch-recovery adds a recovery entry to the boot menu: a self-contained image on the ESP that boots a Btrfs snapshot, rolls back to it or chroots into the system, also when the system itself no longer boots.

## Requirements

Arch Linux as archinstall installs it with its defaults plus Snapper:

- UEFI and mkinitcpio
- systemd-boot 260 or newer on the ESP: `sudo bootctl update` updates it
- the ESP at `/boot`, mounted by its line in `/etc/fstab`, with about 120 MB free for the recovery and its updates
- no XBOOTLDR partition
- `/` on a Btrfs subvolume below the top level, such as `@`
- `/home` on its own subvolume or file system, such as `@home`
- Snapper with the `root` config and its snapshots in `/.snapshots`, where archinstall and `snapper create-config` put them. A separately mounted `@snapshots` is not supported.
- the recovery does not become systemd-boot's default entry

Recommended:

- [snap-pac](https://archlinux.org/packages/extra/any/snap-pac/) for a snapshot before and after every pacman transaction
- `snapper-cleanup.timer` enabled, so that Snapper deletes old snapshots
- `/var/log` on its own subvolume, such as `@log`, so that a rollback keeps the current logs
- `/var/cache/pacman/pkg` on its own subvolume, such as `@pkg`, so that snapshots leave the package cache out

In archinstall, keep the defaults and set "Btrfs snapshots" to Snapper. To add Snapper later:

```bash
sudo pacman -S snapper
sudo snapper -c root create-config /
sudo systemctl enable --now snapper-timeline.timer snapper-cleanup.timer
```

## Install

From the [AUR](https://aur.archlinux.org/packages/arch-recovery), for example with yay, then set it up:

```bash
yay -S arch-recovery
sudo arch-recovery setup
```

Installing the package changes nothing on the ESP or in NVRAM. `setup` checks the requirements and names the fix for each one that is not met. It installs the recovery only when all are met. When the kernel has been updated since the last boot, reboot before `setup`.

pacman keeps the recovery up to date. After a kernel update, the new kernel goes into the recovery after a reboot, at the next package install or update or with `sudo arch-recovery rebuild`.

- `sudo arch-recovery check` runs the same checks and shows the state of the recovery without changing anything.
- `sudo arch-recovery remove` removes the recovery from the ESP and NVRAM. The package stays.

## Usage

Each step in pictures: [screenshots](docs/screenshots.md).

### Start the recovery

Choose "Arch Linux Recovery" in the systemd-boot menu. If systemd-boot does not start, choose it in the firmware's boot menu. `systemctl reboot --boot-loader-entry=arch-recovery.efi` reboots straight into it.

### The menu

Arrow keys and Enter choose, typing filters the list, Esc goes back. Shift with the arrow or page keys scrolls the text below the list.

1. **Boot a snapshot**: choose a snapshot, then one of its kernels. Changes to `/` last until the next boot.
2. **Roll back to a snapshot**: a writable copy of the snapshot becomes `/`, with its kernels on the ESP.
3. **Chroot into the system**: the installed system starts in a container with its fstab mounted. Ctrl+] three times leaves it.
4. **Reboot**

The recovery works on `/` only: `/home` is always the current one.

### In a booted snapshot

In the desktop, a notification offers to roll back to the snapshot. The rollback runs in a terminal and asks for a password. Without the notification (it needs libnotify), run `/usr/local/lib/arch-recovery/rollback` as root, for example with `run0` (systemd 256 and later) or `sudo`.

### Undo a rollback

A rollback keeps the previous `/` as the read-only snapshot "before rollback to #N". To undo the rollback, roll back to that snapshot. Snapper's number cleanup deletes it later, as it does snap-pac's snapshots.

## Limits

- With `default @saved` in `/boot/loader/loader.conf`, booting the recovery makes it the default entry. archinstall writes no `default` line.
- Snapshots with mkinitcpio older than 42 do not boot from the recovery.
- With boot loader entries instead of unified kernel images, a snapshot started from the recovery boots with the recovery's kernel parameters. `sudo arch-recovery check` names the missing ones.
- A received read-only subvolume (`btrfs receive`) nested in `/` stops a rollback, which is then undone. Keep received backups outside `@`.
- Other Linux installations on the same ESP: a rollback removes only the kernel files that this system's mkinitcpio presets name. One with arch-recovery replaces this system's recovery.
- The recovery never resumes a hibernated system. The chroot and a rollback write to the disk even when a hibernated system waits to resume.
- The menu's keyboard layout is US for a `KEYMAP` that systemd's `kbd-model-map` does not convert, such as `pl`. `localectl --no-convert set-x11-keymap pl` sets it.
- An encrypted root unlocks with its LUKS password only. FIDO2 and TPM2 are not supported yet.
- Secure Boot: sbctl signs the recovery only when it is built while Secure Boot is on with sbctl's keys enrolled. After turning Secure Boot on, run `sudo arch-recovery rebuild` once, else the firmware refuses the unsigned recovery until its next build.
- A rollback to a snapshot from before the sbctl setup needs Secure Boot off. Keep it off until sbctl is set up again in the restored system.

## License

[GPL-3.0-or-later](LICENSE)

Inspired by [CachyOS's recovery](https://github.com/CachyOS/cachyos-recovery).
