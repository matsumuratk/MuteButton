#!/bin/zsh
# アプリアイコンを描画し Resources/Icon/AppIcon.icns を生成する。
set -eu
cd "$(dirname "$0")/.."
SET=.build/AppIcon.iconset
mkdir -p Resources/Icon "$SET"
swift tools/make-icon.swift Resources/Icon/AppIcon-1024.png
for s in 16 32 128 256 512; do
    sips -z $s $s Resources/Icon/AppIcon-1024.png --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) Resources/Icon/AppIcon-1024.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/Icon/AppIcon.icns
echo "wrote Resources/Icon/AppIcon.icns"
