arch-recovery(8)

# NAME

arch-recovery - build and install the recovery boot entry of this system

# SYNOPSIS

*arch-recovery* _command_

# DESCRIPTION

*arch-recovery* builds the recovery of this system and installs it on the
ESP: a unified kernel image with a menu to boot a Snapper snapshot of the
root file system, to roll back to one, to repair the installed system in a
container or to reboot. The recovery starts also when the installed system
does not.

The image is built with *mkinitcpio*(8) from the installed packages and the
running kernel. The package's pacman hook builds it again when one of these
packages changes. After a kernel update this happens at the first package
install or update after a reboot.

A booted snapshot keeps changes to the root in memory until the next boot.
A rollback replaces the root subvolume with a writable copy of the
snapshot, installs the snapshot's kernels on the ESP and keeps the previous
root as a read-only snapshot with the description "before rollback to #N".
Neither touches _/home_, _/var/log_ or the package cache.

# COMMANDS

All commands but *help* need root.

*rebuild*
	Build the recovery image and install it on the ESP with its kernel
	command line addon and its firmware boot entry. The current image stays
	until the new one is on the ESP. The image takes the running kernel, in
	the chroot of a new installation the only installed kernel.

	When the build cannot run now, the next package install or update runs
	it: without a mounted ESP, without a UEFI boot, in a container or when
	the running kernel is no longer installed (after a kernel update, until
	the reboot). In a booted snapshot it does nothing.

*help*, *-h*, *--help*
	Show the usage.

*hook-update*
	Internal, run by pacman after package installs and updates, with the
	packages on standard input. Builds the image when one of its packages
	changed, a build is pending or the image is missing from the ESP, else
	installs a new addon when the root file system, its LUKS device or the
	console keymap changed. When adding the firmware boot entry failed
	before, it tries again at every package install or update until the
	entry is in place. These tries only warn when they fail.

*hook-remove*
	Internal, run by pacman before the package is removed. Removes the
	image, its addon, the firmware boot entry and _/var/lib/arch-recovery_.

# BOOT ENTRIES

systemd-boot lists _EFI/Linux/arch-recovery.efi_ on the ESP by itself, as
"Arch Linux Recovery". It sorts after the system's own unified kernel images
and so never becomes the default entry, unless _loader.conf_ has
*default @saved* and the recovery was booted last. Boot loader entries in
_loader/entries_ without a *sort-key* line sort after the recovery: with only
those and no *default* line in _loader.conf_, the recovery is the default
entry. *rebuild* warns when *bootctl list* shows the recovery as the default
entry.

The firmware boot entry "Arch Linux Recovery", at the end of BootOrder,
loads the same file.

To start the recovery once from the running system:

```
systemctl reboot --boot-loader-entry=arch-recovery.efi
```

# FILES

_/usr/lib/arch-recovery/_
	The image's menu, its shared functions and its mkinitcpio configuration
	and hooks.

_/var/lib/arch-recovery/_
	The last image built, the packages it is made of, the command line of
	the addon and the marks of a pending build or firmware boot entry. On
	Btrfs a subvolume, so snapshots of the root leave it out. Deleting the
	mark _firmware-pending_ there stops the tries to add the firmware boot
	entry until the next build.

_EFI/Linux/arch-recovery.efi_ on the ESP
	The recovery image.

_EFI/Linux/arch-recovery.efi.extra.d/root.addon.efi_ on the ESP
	The kernel command line of the recovery: the root file system, its LUKS
	device and the console keymap of this system. The next package install,
	update or *rebuild* replaces it when one of them changed.

_/etc/vconsole.conf_
	*KEYMAP* is the console keymap of the recovery, also for the LUKS
	password. *XKBLAYOUT* and *XKBVARIANT* are the keyboard layout of the
	menu, read at each start of the recovery. Without *XKBLAYOUT* the menu
	takes the layout of *KEYMAP* from systemd's table
	_/usr/share/systemd/kbd-model-map_, as *localectl*(1) does. A keymap the
	table lacks gives US.

_/usr/share/libalpm/hooks/95-arch-recovery.hook_
	The pacman hook that runs *hook-update*.

_/usr/share/libalpm/hooks/60-arch-recovery-remove.hook_
	The pacman hook that runs *hook-remove*.

_/usr/local/lib/arch-recovery/rollback_ in a booted snapshot
	Rolls back to the booted snapshot. Run it as root. With libnotify, a
	notification in the desktop of the snapshot offers to run it in a
	terminal.

# EXIT STATUS

*0*
	Success.

*1*
	The command failed or *rebuild* built nothing. Its message says why.

*2*
	An unknown command or none.

# SEE ALSO

*snapper*(8), *mkinitcpio*(8), *systemd-boot*(7), *bootctl*(1),
*efibootmgr*(8), *vconsole.conf*(5), *alpm-hooks*(5)
