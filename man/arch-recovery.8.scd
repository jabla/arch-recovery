arch-recovery(8)

# NAME

arch-recovery - build and install the recovery boot entry of this system

# SYNOPSIS

*arch-recovery* _command_

# DESCRIPTION

*arch-recovery* builds a recovery of this system and installs it on the ESP: a
unified kernel image with a menu to boot a Snapper snapshot, roll back to one
or chroot into the system.

See the README at https://github.com/jabla/arch-recovery for the
requirements, checks and limits.

# COMMANDS

*help*, *-h* and *--help* show the usage. All other commands need root.

*setup*
	Check this system and print each result, a failure with its fix. When
	all requirements are met, record the system as set up, build the
	recovery, install it on the ESP and add its firmware boot entry.

*check*
	Run the same checks and show the state of the recovery: whether the
	system is set up, whether the image is up to date, whether it is on the
	ESP and its firmware boot entry. Changes nothing.

*rebuild*
	On a system set up: check the requirements, then build the recovery and
	install it on the ESP with its firmware boot entry. The current image
	stays until the new one is on the ESP. Run it once after creating or
	rotating sbctl's keys.

*remove*
	Remove the recovery: its files on the ESP, its firmware boot entry and
	the contents of _/var/lib/arch-recovery_. The package stays.

*hook-update*
	Internal, run by pacman after package installs and updates. On a system
	set up, it brings the recovery up to date after a change of its
	packages, the root file system, its LUKS device or the console keymap.
	After an update of the running kernel, it does so at its first run after
	a reboot. It fails while a check fails.

*hook-remove*
	Internal, run by pacman before the package is removed. Removes the
	recovery as *remove* does.

# FILES

_/usr/lib/arch-recovery/_
	The image's menu, its shared functions and its mkinitcpio configuration
	and hooks.

_/var/lib/arch-recovery/_
	The record of *setup* (the file _set-up_), the packages of the image and
	the marks of a pending build or firmware boot entry. On Btrfs a
	subvolume, so snapshots of the root leave it out.

_EFI/Linux/arch-recovery.efi_ on the ESP
	The recovery image, "Arch Linux Recovery" in the boot menus of
	systemd-boot and the firmware.

_/etc/vconsole.conf_
	*KEYMAP* is the console keymap of the recovery, also for the LUKS
	password. *XKBLAYOUT* and *XKBVARIANT* are the keyboard layout of its
	menu, read at each start. Without *XKBLAYOUT* the menu takes the layout
	that *localectl*(1) derives from *KEYMAP*. For a keymap without one, such
	as _pl_, the menu's layout is US. *localectl --no-convert set-x11-keymap pl*
	sets it.

_/usr/share/libalpm/hooks/95-arch-recovery.hook_
	Runs *hook-update*. _60-arch-recovery-remove.hook_ there runs *hook-remove*.

_/usr/local/lib/arch-recovery/rollback_ in a booted snapshot
	Rolls back to the booted snapshot. Run it as root.

# EXIT STATUS

*arch-recovery* exits 0 on success and 1 when a check failed or an error
occurred. Without a command or with an unknown one, it shows the usage and
exits 2.

# NOTES

A received read-only subvolume (*btrfs receive*) nested in _/_ stops a rollback,
which is then undone. Keep received backups outside the root subvolume.

# SEE ALSO

*snapper*(8), *mkinitcpio*(8), *systemd-boot*(7), *bootctl*(1),
*efibootmgr*(8), *vconsole.conf*(5), *alpm-hooks*(5)
