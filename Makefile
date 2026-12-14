# SPDX-FileCopyrightText: 2026 Michael Resch
# SPDX-License-Identifier: EUPL-1.2
#
# make            build app + CLI (universal binary) -> build/
# make test       tests
# make cli|app    one of them
# make run        build and launch the app
# make dist       DMG, CLI zip and install.sh for a release -> dist/
# make install    app to /Applications, ip-tool-for-axis-cli to /usr/local/bin
# make uninstall
# make clean
#
# The build folder lives outside the repo on purpose (keeps the repo clean; protects against
# sync services such as Nextcloud, whose extended attributes make codesign fail with
# “resource fork, Finder information, or similar detritus not allowed”).
# Copy binaries with install -m 755: cp onto an existing file keeps that file's mode.
#
# The version comes from the Git tag (scripts/version.sh). It goes into the app's Info.plist
# and, embedded as __TEXT,__info_plist, into the CLI binary – AppVersion reads it from there.

APP_NAME  := IP Tool for AXIS
BUNDLE_ID := io.github.reschcloud.iptoolforaxis
CLI       := ip-tool-for-axis-cli
VERSION   ?= $(shell sh scripts/version.sh)
SCRATCH   ?= $(HOME)/Library/Caches/ip-tool-for-axis-macos/build
ARCHS     ?= --arch arm64 --arch x86_64
# Signing: "-" = ad hoc; for releases e.g. SIGN_ID="Developer ID Application: …"
SIGN_ID   ?= -
PREFIX    ?= /usr/local
# SwiftPM's multi-arch build (xcbuild) records the deployment target as the SDK version in the
# binary (LC_BUILD_VERSION "sdk 14.0"). AppKit then runs the app in compatibility mode, without
# Liquid Glass on macOS 26+. The app binary gets the real SDK version written back (vtool).
MIN_OS    := 14.0
SDK_VER   ?= $(shell xcrun --sdk macosx --show-sdk-version)

SWIFT     := swift
SWIFTOPTS := --scratch-path "$(SCRATCH)"
OUT       := build
DIST      := dist
APP       := $(OUT)/$(APP_NAME).app
CLIPLIST  := $(SCRATCH)/cli-Info.plist
DMGROOT   := $(SCRATCH)/dmg

.PHONY: all app cli test run dist install uninstall clean version FORCE

all: app cli

version:
	@echo $(VERSION)

test:
	$(SWIFT) test $(SWIFTOPTS)

# Rewritten only when the version changes, so the CLI is not relinked needlessly
$(CLIPLIST): FORCE
	@mkdir -p "$(SCRATCH)"
	@printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
		'<plist version="1.0"><dict>' \
		'<key>CFBundleIdentifier</key><string>$(BUNDLE_ID).cli</string>' \
		'<key>CFBundleName</key><string>$(CLI)</string>' \
		'<key>CFBundleShortVersionString</key><string>$(VERSION)</string>' \
		'<key>CFBundleVersion</key><string>$(VERSION)</string>' \
		'</dict></plist>' > "$(CLIPLIST).new"
	@if cmp -s "$(CLIPLIST).new" "$(CLIPLIST)"; then rm -f "$(CLIPLIST).new"; else mv "$(CLIPLIST).new" "$(CLIPLIST)"; fi

FORCE:

cli: $(CLIPLIST)
	$(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --product $(CLI) \
		-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$(CLIPLIST)"
	@mkdir -p $(OUT)
	install -m 755 "$$($(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --show-bin-path)/$(CLI)" $(OUT)/$(CLI)
	codesign --force --sign "$(SIGN_ID)" --options runtime --identifier $(BUNDLE_ID).cli $(OUT)/$(CLI)

app:
	$(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --product IPToolForAxis
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	install -m 755 "$$($(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --show-bin-path)/IPToolForAxis" "$(APP)/Contents/MacOS/IPToolForAxis"
	vtool -set-build-version macos $(MIN_OS) $(SDK_VER) -replace \
		-output "$(APP)/Contents/MacOS/IPToolForAxis" "$(APP)/Contents/MacOS/IPToolForAxis"
	sed -e 's/@VERSION@/$(VERSION)/g' -e 's/@BUNDLE_ID@/$(BUNDLE_ID)/g' \
		Resources/Info.plist > "$(APP)/Contents/Info.plist"
	# Localized Info.plist values (local network dialog); app texts come from AxisCore (tr)
	cp -R Resources/en.lproj Resources/de.lproj "$(APP)/Contents/Resources/"
	cp LICENSE "$(APP)/Contents/Resources/LICENSE.txt"
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	xattr -cr "$(APP)"
	codesign --force --sign "$(SIGN_ID)" --options runtime "$(APP)"

run: app
	open "$(APP)"

# Fixed file names: packaging/install.sh downloads releases/latest/download/<name>
dist: all
	rm -rf "$(DIST)" "$(DMGROOT)"
	mkdir -p "$(DIST)" "$(DMGROOT)"
	cp -R "$(APP)" "$(DMGROOT)/"
	ln -s /Applications "$(DMGROOT)/Applications"
	hdiutil create -quiet -volname "$(APP_NAME)" -srcfolder "$(DMGROOT)" -format UDZO -ov "$(DIST)/IP-Tool-for-AXIS.dmg"
	cd $(OUT) && zip -q -X "../$(DIST)/$(CLI).zip" $(CLI)
	cp packaging/install.sh $(DIST)/install.sh
	cd $(DIST) && shasum -a 256 IP-Tool-for-AXIS.dmg $(CLI).zip install.sh > SHA256SUMS

install: all
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(APP)" /Applications/
	install -d $(PREFIX)/bin
	install -m 755 $(OUT)/$(CLI) $(PREFIX)/bin/$(CLI)

uninstall:
	rm -rf "/Applications/$(APP_NAME).app" "$(PREFIX)/bin/$(CLI)"

clean:
	rm -rf "$(OUT)" "$(DIST)" "$(SCRATCH)"
