# SPDX-FileCopyrightText: 2026 Michael Resch
# SPDX-License-Identifier: EUPL-1.2
#
# make            build app + CLI (universal binary) -> build/
# make test       tests
# make cli|app    one of them
# make run        build and launch the app
# make install    app to /Applications, ip-tool-for-axis-cli to /usr/local/bin
# make clean
#
# The build folder lives outside the repo on purpose (keeps the repo clean; protects against
# sync services such as Nextcloud, whose extended attributes make codesign fail with
# “resource fork, Finder information, or similar detritus not allowed”).
# Copy binaries with install -m 755: cp onto an existing file keeps that file's mode.

APP_NAME  := IP Tool for AXIS
BUNDLE_ID := io.github.reschcloud.iptoolforaxis
VERSION   := $(shell sed -n 's/.*string = "\(.*\)"/\1/p' Sources/AxisCore/Version.swift)
SCRATCH   ?= $(HOME)/Library/Caches/ip-tool-for-axis-macos/build
ARCHS     ?= --arch arm64 --arch x86_64
# Signing: "-" = ad hoc; for releases e.g. SIGN_ID="Developer ID Application: …"
SIGN_ID   ?= -
PREFIX    ?= /usr/local

SWIFT     := swift
SWIFTOPTS := --scratch-path "$(SCRATCH)"
OUT       := build
APP       := $(OUT)/$(APP_NAME).app

.PHONY: all app cli test run install uninstall clean

all: app cli

test:
	$(SWIFT) test $(SWIFTOPTS)

cli:
	$(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --product ip-tool-for-axis-cli
	@mkdir -p $(OUT)
	install -m 755 "$$($(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --show-bin-path)/ip-tool-for-axis-cli" $(OUT)/ip-tool-for-axis-cli
	codesign --force --sign "$(SIGN_ID)" --options runtime $(OUT)/ip-tool-for-axis-cli

app:
	$(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --product IPToolForAxis
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	install -m 755 "$$($(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --show-bin-path)/IPToolForAxis" "$(APP)/Contents/MacOS/IPToolForAxis"
	sed -e 's/@VERSION@/$(VERSION)/g' -e 's/@BUNDLE_ID@/$(BUNDLE_ID)/g' \
		Resources/Info.plist > "$(APP)/Contents/Info.plist"
	# Localized Info.plist values (local network dialog); app texts come from AxisCore (tr)
	cp -R Resources/en.lproj Resources/de.lproj "$(APP)/Contents/Resources/"
	xattr -cr "$(APP)"
	codesign --force --sign "$(SIGN_ID)" --options runtime "$(APP)"

run: app
	open "$(APP)"

install: all
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(APP)" /Applications/
	install -d $(PREFIX)/bin
	install -m 755 $(OUT)/ip-tool-for-axis-cli $(PREFIX)/bin/ip-tool-for-axis-cli

uninstall:
	rm -rf "/Applications/$(APP_NAME).app" $(PREFIX)/bin/ip-tool-for-axis-cli

clean:
	rm -rf $(OUT) "$(SCRATCH)"
