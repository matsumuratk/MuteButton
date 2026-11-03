#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/ABShutterProbe.app/Contents/MacOS diagnostics
swiftc -module-cache-path .build/module-cache "$PWD/tools/observe-hid.swift" -o .build/ABShutterProbe.app/Contents/MacOS/ABShutterProbe
cat > .build/ABShutterProbe.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.mutebutton.ABShutterProbe</string>
<key>CFBundleName</key><string>ABShutterProbe</string>
<key>CFBundleExecutable</key><string>ABShutterProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - .build/ABShutterProbe.app
