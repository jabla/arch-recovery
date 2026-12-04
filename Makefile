# make: the man page (scdoc)
# make install DESTDIR=<dir>: install below <dir>
# make check: shellcheck and the bats unit tests
# make dist: the source tarball for the PKGBUILD
# make clean: remove what make and make dist wrote
LIB := /usr/lib/arch-recovery
VERSION = $(shell sed -n 's/^pkgver=//p' PKGBUILD)
MAN := man/arch-recovery.8

SCRIPTS := $(wildcard bin/* lib/*.sh initcpio/install/* initcpio/hooks/* \
	image/usr/lib/arch-recovery/* \
	tests/image/*.sh tests/unit/*.bash tests/unit/*.bats tests/unit/stubs/*)

.PHONY: all install check shellcheck test dist clean
.DELETE_ON_ERROR:

all: $(MAN)

$(MAN): $(MAN).scd
	scdoc < $< > $@

install: $(MAN)
	install -Dm755 bin/arch-recovery -t '$(DESTDIR)/usr/bin'
	install -Dm644 lib/*.sh -t '$(DESTDIR)$(LIB)/lib'
	install -Dm644 initcpio/mkinitcpio.conf initcpio/cmdline -t '$(DESTDIR)$(LIB)/initcpio'
	install -Dm644 initcpio/install/* -t '$(DESTDIR)$(LIB)/initcpio/install'
	install -Dm644 initcpio/hooks/* -t '$(DESTDIR)$(LIB)/initcpio/hooks'
	cp -dR --preserve=mode image '$(DESTDIR)$(LIB)/'
	install -Dm644 libalpm/hooks/*.hook -t '$(DESTDIR)/usr/share/libalpm/hooks'
	install -Dm644 tmpfiles.d/arch-recovery.conf -t '$(DESTDIR)/usr/lib/tmpfiles.d'
	install -Dm644 $(MAN) -t '$(DESTDIR)/usr/share/man/man8'

check: shellcheck test

shellcheck:
	shellcheck -x $(SCRIPTS)

test:
	bats tests/unit

dist:
	tar --transform 's,^,arch-recovery-$(VERSION)/,S' -czf arch-recovery-$(VERSION).tar.gz \
		Makefile LICENSE bin lib initcpio image libalpm tmpfiles.d $(MAN).scd

clean:
	rm -f $(MAN) arch-recovery-$(VERSION).tar.gz
