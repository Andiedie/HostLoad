#!/bin/sh
set -eu
cd "$(dirname "$0")"
project_dir=$PWD
app="$project_dir/build/HostLoad.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$project_dir/Resources/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/Resources/HostLoad.icns" "$app/Contents/Resources/HostLoad.icns"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp NOTICE.md "$app/Contents/Resources/NOTICE.md"
xcrun swiftc -swift-version 5 -O -whole-module-optimization -target "$(uname -m)-apple-macos13.0" -module-name HostLoad Sources/*.swift -o "$app/Contents/MacOS/HostLoad"
codesign --force --sign - --identifier fun.ssoo.HostLoad "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"