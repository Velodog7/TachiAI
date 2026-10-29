#!/bin/sh
# Builds hud/build/Slap Down HUD.app from SlapDownHUD.m with the Command Line
# Tools' clang: no Xcode, and no swiftc (it can't import Foundation on this Mac).
# AppIcon.icns is the site's sumo face, drawn by headless Chrome from icon.html.
set -e
cd "$(dirname "$0")"
APP="build/Slap Down HUD.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=13.0 -framework Cocoa -framework Security SlapDownHUD.m -o "$APP/Contents/MacOS/SlapDownHUD"
cp Info.plist "$APP/Contents/Info.plist"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "built: hud/$APP"
