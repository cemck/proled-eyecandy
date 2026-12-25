#!/bin/zsh
set -eu
cd "${0:A:h}"
app="${1:-$HOME/Applications/PROLED Eyecandy.app}"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
xcrun clang -O2 -Wall -fobjc-arc -framework AppKit -framework CoreDisplay -framework Metal -framework MetalKit -framework QuartzCore -F"$(xcrun --show-sdk-path)/System/Library/PrivateFrameworks" -framework DisplayServices -framework SkyLight -framework ServiceManagement main.m -o "$app/Contents/MacOS/PROLED Eyecandy"
codesign --force --sign - "$app"
