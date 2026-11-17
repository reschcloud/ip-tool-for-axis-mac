# SPDX-License-Identifier: GPL-3.0-or-later
#
# make            build app + CLI (universal binary) -> build/
# make test       tests
# make cli|app    one of them
# make run        build and launch the app
# make install    app to /Applications, axisctl to /usr/local/bin
# make clean
#
# The build folder lives outside the repo on purpose (keeps the repo clean; protects against
# sync services such as Nextcloud, whose extended attributes make codesign fail with
# “resource fork, Finder information, or similar detritus not allowed”).
# Copy binaries with install -m 755: cp onto an existing file keeps that file's mode.

APP_NAME  := Axis IP Tool
BUNDLE_ID := io.github.reschcloud.AxisIpTool
VERSION   := $(shell sed -n 's/.*string = "\(.*\)"/\1/p' Sources/AxisCore/Version.swift)
SCRATCH   ?= $(HOME)/Library/Caches/axis_ip_tool_macos/build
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
	$(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --product axisctl
	@mkdir -p $(OUT)
	install -m 755 "$$($(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --show-bin-path)/axisctl" $(OUT)/axisctl
	codesign --force --sign "$(SIGN_ID)" --options runtime $(OUT)/axisctl

app:
	$(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --product AxisIPTool
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	install -m 755 "$$($(SWIFT) build -c release $(SWIFTOPTS) $(ARCHS) --show-bin-path)/AxisIPTool" "$(APP)/Contents/MacOS/AxisIPTool"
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
	install -m 755 $(OUT)/axisctl $(PREFIX)/bin/axisctl

uninstall:
	rm -rf "/Applications/$(APP_NAME).app" $(PREFIX)/bin/axisctl

clean:
	rm -rf $(OUT) "$(SCRATCH)"
