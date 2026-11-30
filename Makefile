# FujiKit — Build, test, and install `fuji` with embedded macOS TCC Info.plist.
#
# Info.plist is embedded via linker flags here (not .unsafeFlags in Package.swift)
# so downstream SwiftPM consumers can depend on FujiKit cleanly by version tag.

PREFIX ?= /usr/local
BINDIR := $(PREFIX)/bin
INFO_PLIST := Sources/fuji/Info.plist

PLIST_FLAGS := \
	-Xlinker -sectcreate \
	-Xlinker __TEXT \
	-Xlinker __info_plist \
	-Xlinker $(CURDIR)/$(INFO_PLIST)

.PHONY: build release test install uninstall clean verify-plist

build:
	swift build --product fuji $(PLIST_FLAGS)

release:
	swift build -c release --product fuji $(PLIST_FLAGS)

test:
	swift test

install: release
	@mkdir -p $(BINDIR)
	install -m 755 .build/release/fuji $(BINDIR)/fuji
	@echo "Installed fuji to $(BINDIR)/fuji"

uninstall:
	rm -f $(BINDIR)/fuji

verify-plist: release
	otool -P .build/release/fuji | grep -q NSBluetoothAlwaysUsageDescription && echo "OK: Info.plist embedded in .build/release/fuji"

clean:
	swift package clean
