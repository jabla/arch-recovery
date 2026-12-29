# Convert the Btrfs layout

A rollback replaces the root subvolume and leaves `/home` as it is. This requires `/` and `/home` in separate Btrfs subvolumes and the snapshots inside the root subvolume.

This guide shows how to convert an installed system to meet the [requirements](../README.md#requirements):

- [Move the system into subvolumes](#move-the-system-into-subvolumes)
- [Move `@snapshots` into the root subvolume](#move-snapshots-into-the-root-subvolume)

## Move the system into subvolumes

`/` is at the top level of the Btrfs file system. These steps move the running system into four subvolumes:

| Subvolume | Mounted at |
|---|---|
| `@` | `/` |
| `@home` | `/home` |
| `@log` | `/var/log` |
| `@pkg` | `/var/cache/pacman/pkg` |

The old system stays in the top level of the file system until step 5 deletes it. Its boot entry starts it until then.

Back up your data first. A mistyped path in these commands deletes the wrong files.

### Before you start

Reboot to make sure that the installed kernel is running. Do not update until step 5 is done: both systems use the kernel in `/boot`.

```bash
findmnt -no SOURCE,FSROOT /
sudo btrfs subvolume list /
sudo bootctl status | grep 'Current Entry'
```

- `findmnt` prints the root partition, such as `/dev/nvme0n1p2`, followed by `/`. The partition is `<root>` below.
- `btrfs subvolume list` lists nothing or only `var/lib/machines` and `var/lib/portables`. systemd creates these two for containers and portable services. These steps do not cover files in them, other subvolumes or a swap file on Btrfs.
- `bootctl status` prints the entry that booted the system. A name with `.conf` is a boot loader entry, `<entry>` below. `arch-linux.efi` is a unified kernel image. These steps do not cover other `.efi` names.
- These steps cover one kernel, `linux`.

### 1. Stop the desktop

Log out, switch to a TTY (Ctrl+Alt+F3) and log in there. ssh works too. Then:

```bash
sudo -i
systemctl isolate multi-user.target
loginctl list-sessions
```

Files written after the snapshot of step 2 stay in the old system. After a few seconds, `loginctl` must not list sessions of other users. Stop your own programs that write to your home in the background, such as a sync client.

### 2. Create the subvolumes

```bash
btrfs subvolume snapshot / /@
rmdir /@/var/lib/machines /@/var/lib/portables
btrfs subvolume snapshot /@ /@home
cd /@home && find . -mindepth 1 -maxdepth 1 ! -name home -exec rm -rf {} +
mv /@home/home/* /@home/ && rmdir /@home/home
btrfs subvolume create /@log /@pkg
cp -a /@/var/log/. /@log/
cp -a /@/var/cache/pacman/pkg/. /@pkg/
cd /@ && find home var/log var/cache/pacman/pkg -mindepth 1 -delete
```

The `rmdir` removes the empty directories that the snapshot has in place of systemd's two subvolumes. systemd creates them again in `@` at the next boot. Skip the line if `btrfs subvolume list` listed nothing.

Open `/@/etc/fstab` in an editor. In the line for `/`, change `subvol=/` to `subvol=/@`. Below it, add three copies of the line for the other subvolumes. `<uuid>` and `<options>` stay as in your line:

```
UUID=<uuid>  /                      btrfs  <options>,subvol=/@      0 0
UUID=<uuid>  /home                  btrfs  <options>,subvol=/@home  0 0
UUID=<uuid>  /var/log               btrfs  <options>,subvol=/@log   0 0
UUID=<uuid>  /var/cache/pacman/pkg  btrfs  <options>,subvol=/@pkg   0 0
```

To undo: `cd / && btrfs subvolume delete --recursive /@*`, then `systemctl isolate graphical.target`.

### 3. Boot the new layout once

With boot loader entries:

```bash
cd /boot/loader/entries
sed '/^options/ s/$/ rootflags=subvol=@/' <entry> > arch-subvol.conf
systemctl reboot --boot-loader-entry=arch-subvol.conf
```

With unified kernel images:

```bash
sed -i 's/$/ rootflags=subvol=@/' /@/etc/kernel/cmdline
mkinitcpio --cmdline /@/etc/kernel/cmdline -U /boot/EFI/Linux/arch-linux-subvol.efi
systemctl reboot --boot-loader-entry=arch-linux-subvol.efi
```

Only this one boot starts the new layout. If it does not come up, reset the machine. The next boot starts the old system.

To undo: in the old system, `rm /boot/loader/entries/arch-subvol.conf` or `rm /boot/EFI/Linux/arch-linux-subvol.efi`, then undo step 2.

### 4. Make the new layout the default

`findmnt -lt btrfs -o TARGET,FSROOT` lists `/@`, `/@home`, `/@log` and `/@pkg`. Log in to the desktop and check your files. Then continue as root.

With boot loader entries:

```bash
echo 'default arch-subvol.conf' >> /boot/loader/loader.conf
```

With unified kernel images:

```bash
mv /boot/EFI/Linux/arch-linux.efi /boot/EFI/Linux/arch-linux-flat.efi
mkinitcpio -P && rm /boot/EFI/Linux/arch-linux-subvol.efi
```

The boot menu still lists the old system as `<entry>` or `arch-linux-flat.efi`.

To undo: remove the line `default arch-subvol.conf` or move `arch-linux-flat.efi` back to `arch-linux.efi`. Reboot, then undo step 3 in the old system. This deletes everything written in the new system.

### 5. Delete the old system

Reboot, then check which system is running:

```bash
findmnt -no FSROOT /
```

It must print `/@`. If it prints `/`, the old system is running: do not continue. Then, as root:

```bash
mount -o subvolid=5 <root> /mnt
btrfs subvolume show / | grep 'Creation time'
find /mnt/home -newerct '<creation time>'
```

`<creation time>` is the time that `btrfs subvolume show` prints. `find` lists what changed in the old `/home` after the snapshot. Copy what you need, for example with `cp -a /mnt/home/<user>/<file> /home/<user>/`.

```bash
ls /mnt
cd /mnt && find . -mindepth 1 -maxdepth 1 ! -name '@*' -exec rm -rf {} +
cd / && umount /mnt
```

`ls` lists `@`, `@home`, `@log`, `@pkg` and the old system. The `find` line deletes everything except the four subvolumes.

Delete the old boot files too:

- boot loader entries: `rm /boot/loader/entries/<entry>`, also for each other entry that `bootctl list` shows without `rootflags=subvol=@`
- unified kernel images: `rm /boot/EFI/Linux/arch-linux-flat.efi`

There is no way back after this step. Continue with `sudo arch-recovery setup`. It prints the commands that set up Snapper.

## Move `@snapshots` into the root subvolume

The subvolume `@snapshots` is mounted at `/.snapshots`. These steps move it into `@` with all its snapshots.

`findmnt -nvo SOURCE /` prints the root partition, `<root>` below. As root:

```bash
umount /.snapshots
mount -o subvolid=5 <root> /mnt
mv -T /mnt/@snapshots /mnt/@/.snapshots
umount /mnt
```

Remove the line for `/.snapshots` from `/etc/fstab` and from the snapshots. Otherwise a rollback to one of them would not boot:

```bash
sed -i '\|[[:space:]]/\.snapshots[[:space:]]|d' /etc/fstab
for s in /.snapshots/*/snapshot; do
    btrfs property set "$s" ro false
    sed -i '\|[[:space:]]/\.snapshots[[:space:]]|d' "$s/etc/fstab"
    btrfs property set "$s" ro true
done
```

`snapper list` shows the same snapshots as before. Continue with `sudo arch-recovery setup`.
