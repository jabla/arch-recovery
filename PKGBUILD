# Maintainer: jabla <jabla3000@duck.com>
# Builds the tarball of this checkout ("make dist", CI). The AUR package
# fetches the git tag v$pkgver with a checksum.

pkgname=arch-recovery
pkgver=0.2.0
pkgrel=1
pkgdesc='Recovery boot entry: boot Btrfs snapshots, roll back to one or chroot into the system'
arch=(any)
url='https://github.com/jabla/arch-recovery'
license=(GPL-3.0-or-later)
depends=(
  attr
  bash
  btrfs-progs
  coreutils
  cryptsetup
  dbus
  diffutils
  efibootmgr
  findutils
  fontconfig
  fzf
  gawk
  glibc
  grep
  jq
  kbd
  kexec-tools
  kmod
  kmscon
  'mkinitcpio>=42'
  ncurses
  pacman
  pango
  sed
  systemd
  systemd-ukify
  ttf-dejavu
  util-linux
  xkeyboard-config
)
makedepends=(scdoc)
optdepends=(
  'libnotify: offer the rollback in a notification after booting a snapshot'
  'sbctl: signing for Secure Boot'
)
source=("$pkgname-$pkgver.tar.gz")
sha256sums=('SKIP')

build() {
  cd "$pkgname-$pkgver"
  make
}

package() {
  cd "$pkgname-$pkgver"
  make DESTDIR="$pkgdir" install
}
