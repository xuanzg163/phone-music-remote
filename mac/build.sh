#!/bin/bash
set -eu
cd "$(dirname "$0")"
out="${1:-$PWD/build}"
mkdir -p "$out"
app="$out/手机音乐遥控器.app"
base="$app/Contents"
mkdir -p "$base/MacOS" "$base/Resources" "$out/SwiftCache"
cp Info.plist "$base/"
cp AppIcon.icns "$base/Resources/"
/usr/bin/swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx13.0 -module-cache-path "$out/SwiftCache" -O App.swift PlayerView.swift PlayerModel.swift Radio.swift -o "$base/MacOS/PhoneMusicRemote"
/usr/bin/codesign --force --sign - --identifier local.mobilemusic.remote "$app"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app"
/usr/bin/du -sh "$app"
