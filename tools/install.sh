#!/bin/zsh
# ビルドして ~/Applications に配置し、Chrome / Edge 用の Native Messaging ホストを登録する。
set -eu
cd "$(dirname "$0")/.."

zsh tools/build-app.sh

DEST="$HOME/Applications/MuteButton.app"
mkdir -p "$HOME/Applications"
pkill -x MuteButton 2>/dev/null || true
rm -rf "$DEST"
cp -R .build/MuteButton.app "$DEST"

EXTENSION_ID="$(cat Extension/meet/EXTENSION_ID)"
HOST_JSON=$(cat <<JSON
{
  "name": "com.mutebutton.meet",
  "description": "MuteButton Meet bridge",
  "path": "$DEST/Contents/MacOS/MuteButtonHost",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$EXTENSION_ID/"]
}
JSON
)
for dir in "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts" \
           "$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts"; do
    if [[ -d "$(dirname "$dir")" ]]; then
        mkdir -p "$dir"
        print -r -- "$HOST_JSON" > "$dir/com.mutebutton.meet.json"
        echo "registered native host: $dir"
    fi
done

open "$DEST"
echo "installed $DEST"
echo "Meet 拡張: chrome://extensions でデベロッパーモードを有効にし、「パッケージ化されていない拡張機能を読み込む」で $PWD/Extension/meet を選択（ID: $EXTENSION_ID）"
