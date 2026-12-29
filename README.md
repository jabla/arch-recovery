# arch-recovery

![Arch Linux Recovery](docs/images/banner.png)

arch-recovery adds a recovery entry to the boot menu: a self-contained image on the ESP that boots a Btrfs snapshot, rolls back to it or chroots into the system, also when the system itself no longer boots.

## Requirements

archinstall meets them with its default Btrfs layout and "Btrfs snapshots" set to Snapper.

- UEFI with systemd-boot 260 or newer
- the ESP at `/boot` with about 120 MB free
- `/` in a Btrfs subvolume such as `@`, `/home` outside of it. [Convert a system without subvolumes](docs/btrfs-layout.md#move-the-system-into-subvolumes)
- Snapper with its `root` config. [Move a separately mounted `@snapshots`](docs/btrfs-layout.md#move-snapshots-into-the-root-subvolume) into `@` first.

[snap-pac](https://archlinux.org/packages/extra/any/snap-pac/) is recommended. It takes a snapshot before and after every pacman transaction.

## Install

From the [AUR](https://aur.archlinux.org/packages/arch-recovery), for example with yay, then set it up:

```bash
yay -S arch-recovery
sudo arch-recovery setup
```

Installing the package changes nothing on the ESP or in NVRAM. `setup` checks the requirements and names the fix for each one that is not met. It installs the recovery only when all are met. When the kernel has been updated since the last boot, reboot before `setup`.

## Maintenance

The recovery is updated automatically with your system.

- `sudo arch-recovery rebuild` rebuilds it by hand. Run it after creating or rotating sbctl's keys for Secure Boot.
- `sudo arch-recovery check` runs the same checks as `setup` and shows the state of the recovery without changing anything.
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

- An encrypted root unlocks with its LUKS password only. FIDO2 and TPM2 are not supported yet.
- With `default @saved` in `/boot/loader/loader.conf`, booting the recovery makes it the default entry.
- Only one installation per ESP can have a recovery. A second one replaces it.

## License

[GPL-3.0-or-later](LICENSE)

Inspired by [CachyOS's recovery](https://github.com/CachyOS/cachyos-recovery).
