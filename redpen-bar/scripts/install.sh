#!/usr/bin/env bash
# Build redpen-bar in release, assemble a .app bundle, install to /Applications.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="/Applications/RedPen.app"
cd "$HERE"
# Command Line Tools on macOS 27 lack the SwiftUI macro plugin, so prefer a full Xcode.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)/RedpenBar"

# Stage on the same volume so a failed build or signature leaves the installed app usable.
STAGE="$(mktemp -d "/Applications/.redpen-install.XXXXXXXX")"
trap 'rm -r "$STAGE"' EXIT
BUNDLE="$STAGE/RedPen.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
install -m 644 Resources/Info.plist "$BUNDLE/Contents/Info.plist"
install -m 644 Resources/AppIcon.icns "$BUNDLE/Contents/Resources/AppIcon.icns"
install -m 755 "$BIN" "$BUNDLE/Contents/MacOS/RedpenBar"

IDENTITY="${REDPEN_SIGNING_IDENTITY:-Apple Development}"
codesign --force --sign "$IDENTITY" "$BUNDLE"
# Notification Centre checks the signing identity against the bundle requesting access.
REQUIREMENT='=identifier "co.stuntrocket.redpen-bar" and anchor apple generic'
verify() { codesign --verify --strict --verbose=2 -R "$REQUIREMENT" "$1"; }
verify "$BUNDLE"

/usr/bin/swift - "$BUNDLE" "$APP" <<'SWIFT'
import Foundation
let staged = CommandLine.arguments[1], installed = CommandLine.arguments[2]
let flag = FileManager.default.fileExists(atPath: installed) ? RENAME_SWAP : RENAME_EXCL
guard renamex_np(staged, installed, UInt32(flag)) == 0 else { perror("install RedPen.app"); exit(1) }
SWIFT
verify "$APP"
if [ -d "/Applications/redpen-bar.app" ]; then
  mv "/Applications/redpen-bar.app" "$STAGE/legacy.app"
fi
echo "Installed and verified $APP. Relaunch RedPen to use the new build."
