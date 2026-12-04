#!/bin/zsh
# MuteButton.app をビルドして署名する。出力先: .build/MuteButton.app
#
#   zsh tools/build-app.sh                         開発用（Apple Development で署名。アップデート無効）
#   MB_RELEASE=1 MB_VERSION=1.2.3 zsh tools/build-app.sh
#                                                  配布用（Developer ID・Hardened Runtime。tools/release.sh が使う）
set -eu
cd "$(dirname "$0")/.."

RELEASE="${MB_RELEASE:-0}"
VERSION="${MB_VERSION:-0.0.0}"
UPDATE_FEED="https://api.github.com/repos/matsumuratk/MuteButton/releases/latest"

swift build -c release --product MuteButton
swift build -c release --product MuteButtonHost
BIN="$(swift build -c release --show-bin-path)"

APP=.build/MuteButton.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MuteButton" "$BIN/MuteButtonHost" "$APP/Contents/MacOS/"
cp Resources/Sounds/*.aiff Resources/Icon/AppIcon.icns "$APP/Contents/Resources/"
# Meet 拡張。アプリが起動時に ~/Library/Application Support/MuteButton/MeetExtension へ複製する。
ditto Extension/meet "$APP/Contents/Resources/MeetExtension"

BUILD_NUMBER=1
git rev-parse --git-dir >/dev/null 2>&1 && BUILD_NUMBER="$(git rev-list --count HEAD)"
FEED_ENTRY=""
[[ "$RELEASE" == 1 ]] && FEED_ENTRY="<key>MBUpdateFeed</key><string>$UPDATE_FEED</string>"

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
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
$FEED_ENTRY
<key>CFBundleURLTypes</key><array><dict>
  <key>CFBundleURLName</key><string>jp.ex-ture.MuteButton</string>
  <key>CFBundleURLSchemes</key><array><string>mutebutton</string></array>
</dict></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST

# 権限（入力監視・アクセシビリティ）が再ビルドで失われないよう、安定した証明書で署名する。
if [[ "$RELEASE" == 1 ]]; then
    IDENTITY="${MUTEBUTTON_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
    [[ -n "$IDENTITY" ]] || { echo "Developer ID Application 証明書が見つかりません" >&2; exit 1; }
    SIGN_OPTIONS=(--options runtime --timestamp)
else
    IDENTITY="${MUTEBUTTON_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
    if [[ -z "$IDENTITY" ]]; then
        echo "署名証明書が見つからないためアドホック署名します（再ビルドごとに権限の再許可が必要）" >&2
        IDENTITY=-
    fi
    SIGN_OPTIONS=()
fi
codesign --force --sign "$IDENTITY" "${SIGN_OPTIONS[@]}" --identifier jp.ex-ture.MuteButton.Host "$APP/Contents/MacOS/MuteButtonHost"
codesign --force --sign "$IDENTITY" "${SIGN_OPTIONS[@]}" "$APP"
codesign --verify --strict --deep "$APP"
echo "built $APP $VERSION ($BUILD_NUMBER) signed: $IDENTITY"
