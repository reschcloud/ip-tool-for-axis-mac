#!/bin/sh
# SPDX-FileCopyrightText: 2026 Michael Resch
# SPDX-License-Identifier: EUPL-1.2
#
# Installs or updates IP Tool for AXIS (macOS) from the latest GitHub release:
#   curl -fsSL https://github.com/reschcloud/ip-tool-for-axis-macos/releases/latest/download/install.sh | sh
# Removes it again (settings stay):
#   curl -fsSL …/install.sh | sh -s -- --uninstall
#
# The app goes to /Applications, the command line tool to /usr/local/bin (asks for the
# administrator password via sudo if needed). Files downloaded with curl carry no quarantine
# attribute, so Gatekeeper does not block the ad-hoc signed app.
set -eu

REPO="reschcloud/ip-tool-for-axis-macos"
BASE="https://github.com/$REPO/releases/latest/download"
APP="/Applications/IP Tool for AXIS.app"
CLI="/usr/local/bin/ip-tool-for-axis-cli"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# sudo only where the user cannot write
as_root() {
  if [ -w "$1" ]; then shift; "$@"; else shift; sudo "$@"; fi
}

[ "$(uname -s)" = Darwin ] || die "this installer is for macOS"

if [ "${1:-}" = "--uninstall" ]; then
  [ -e "$APP" ] && as_root /Applications rm -r "$APP"
  [ -e "$CLI" ] && as_root /usr/local/bin rm "$CLI"
  echo "IP Tool for AXIS removed. Settings stay in ~/Library/Preferences/io.github.reschcloud.iptoolforaxis.plist,"
  echo "the My Axis session in ~/Library/Application Support/ip-tool-for-axis and downloaded firmware in"
  echo "~/Library/Caches/ip-tool-for-axis – delete them by hand if you no longer need them."
  exit 0
fi
[ $# -eq 0 ] || die "usage: install.sh [--uninstall]"

tmp=$(mktemp -d)
mnt="$tmp/mnt"
cleanup() {
  hdiutil detach -quiet "$mnt" 2>/dev/null || true
  rm -r "$tmp"
}
trap cleanup EXIT

echo "Downloading the latest release …"
for f in IP-Tool-for-AXIS.dmg ip-tool-for-axis-cli.zip SHA256SUMS; do
  curl -fsSL -o "$tmp/$f" "$BASE/$f" || die "download of $f failed"
done
( cd "$tmp" && grep -E ' (IP-Tool-for-AXIS\.dmg|ip-tool-for-axis-cli\.zip)$' SHA256SUMS | shasum -a 256 -c -s ) \
  || die "checksum mismatch – nothing was installed"

mkdir "$mnt"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mnt" "$tmp/IP-Tool-for-AXIS.dmg"
osascript -e 'tell application "IP Tool for AXIS" to quit' >/dev/null 2>&1 || true
[ -e "$APP" ] && as_root /Applications rm -r "$APP"
as_root /Applications cp -R "$mnt/IP Tool for AXIS.app" /Applications/

unzip -q -o "$tmp/ip-tool-for-axis-cli.zip" -d "$tmp"
[ -d /usr/local/bin ] || sudo mkdir -p /usr/local/bin
as_root /usr/local/bin install -m 755 "$tmp/ip-tool-for-axis-cli" "$CLI"

echo "Installed: $APP and $CLI ($("$CLI" version))."
echo "Open “IP Tool for AXIS” from the Applications folder or run ip-tool-for-axis-cli help."
