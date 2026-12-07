#!/bin/zsh
# Build SongFacts.app and copy it to ~/Applications.
set -euo pipefail
cd "${0:A:h}"

APP=build/SongFacts.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O SongFacts.swift -o "$APP/Contents/MacOS/SongFacts"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null

mkdir -p ~/Applications
rm -rf ~/Applications/SongFacts.app
cp -R "$APP" ~/Applications/
echo "Built ~/Applications/SongFacts.app"
