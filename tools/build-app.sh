#!/bin/zsh
# MuteButton.app をビルドして署名する。出力先: .build/MuteButton.app
set -eu
cd "$(dirname "$0")/.."

swift build -c release --product MuteButton
swift build -c release --product MuteButtonHost
BIN="$(swift build -c release --show-bin-path)"

APP=.build/MuteButton.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MuteButton" "$BIN/MuteButtonHost" "$APP/Contents/MacOS/"
cp Resources/Sounds/*.aiff Resources/Icon/AppIcon.icns "$APP/Contents/Resources/"

# アップデート機能が使う取得元。Git 管理外でビルドした場合は空になり、アプリ側で更新を無効にする。
xml() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' <<< "$1"; }
SOURCE_DIR="" SOURCE_COMMIT="" SOURCE_BRANCH="" BUILD_NUMBER=1
if git rev-parse --git-dir >/dev/null 2>&1; then
    SOURCE_DIR="$(xml "$PWD")"
    SOURCE_COMMIT="$(git rev-parse HEAD)"
    SOURCE_BRANCH="$(xml "$(git rev-parse --abbrev-ref HEAD)")"
    BUILD_NUMBER="$(git rev-list --count HEAD)"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>jp.ex-ture.MuteButton</string>
<key>CFBundleName</key><string>MuteButton</string>
<key>CFBundleDisplayName</key><string>MuteButton</string>
<key>CFBundleExecutable</key><string>MuteButton</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>MBSourceDir</key><string>$SOURCE_DIR</string>
<key>MBSourceCommit</key><string>$SOURCE_COMMIT</string>
<key>MBSourceBranch</key><string>$SOURCE_BRANCH</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST

# 権限（入力監視・アクセシビリティ）が再ビルドで失われないよう、安定した証明書で署名する。
IDENTITY="${MUTEBUTTON_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [[ -z "$IDENTITY" ]]; then
    echo "署名証明書が見つからないためアドホック署名します（再ビルドごとに権限の再許可が必要）" >&2
    IDENTITY=-
fi
codesign --force --sign "$IDENTITY" --identifier jp.ex-ture.MuteButton.Host "$APP/Contents/MacOS/MuteButtonHost"
codesign --force --sign "$IDENTITY" "$APP"
echo "built $APP (signed: $IDENTITY)"
