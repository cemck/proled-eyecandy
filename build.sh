#!/bin/zsh
set -eu
cd "${0:A:h}"
app="${1:-$HOME/Applications/PROLED Eyecandy.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp icon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
xcrun clang -arch arm64 -mmacosx-version-min=27.0 -O2 -Wall -fobjc-arc -framework AppKit -framework CoreDisplay -framework Metal -framework MetalKit -framework QuartzCore -F"$(xcrun --show-sdk-path)/System/Library/PrivateFrameworks" -framework DisplayServices -framework SkyLight main.m -o "$app/Contents/MacOS/PROLED Eyecandy"
codesign --force --sign - "$app"
