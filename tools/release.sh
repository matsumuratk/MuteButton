#!/bin/zsh
# 配布用の DMG を作り、公証する。--publish を付けると GitHub Releases に公開する。
#
#   zsh tools/release.sh 1.2.3            build/release/MuteButton-1.2.3.dmg を作る
#   zsh tools/release.sh 1.2.3 --publish  さらにタグ v1.2.3 を push し、リリースを作成する
#
# 公証には App Store Connect API キーを使う。tools/release.env（Git 管理外）か環境変数で指定する:
#   NOTARY_KEY_PATH=/path/to/AuthKey_XXXX.p8  NOTARY_KEY_ID=XXXX  NOTARY_ISSUER=xxxxxxxx-...
set -eu
cd "$(dirname "$0")/.."

VERSION="${1:-}"
PUBLISH="${2:-}"
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "usage: $0 <x.y.z> [--publish]" >&2; exit 64; }
[[ -f tools/release.env ]] && source tools/release.env
: "${NOTARY_KEY_PATH:?NOTARY_KEY_PATH が未設定です}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER:?}"
NOTARY=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")

if [[ "$PUBLISH" == --publish ]]; then
    [[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "未コミットの変更があります" >&2; exit 1; }
    git fetch --quiet origin
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse '@{upstream}')" ]] || { echo "HEAD が push 済みのブランチと一致しません" >&2; exit 1; }
    ! git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null || { echo "タグ v$VERSION は既にあります" >&2; exit 1; }
fi

# リリースの説明の冒頭。続けて GitHub が変更点を自動で書き足す。
release_notes() {
    cat <<NOTES
## インストール

**MuteButton-$VERSION.dmg** をダウンロードして開き、MuteButton.app を「アプリケーション」フォルダにドラッグしてください。インストール済みの場合は、メニューの「アップデート」から更新できます。

下の「Source code」はソースコードの自動アーカイブです。アプリの利用には不要です。
NOTES
}

notarize() {
    local file="$1" out
    echo "公証を申請: $file"
    out="$(xcrun notarytool submit "$file" "${NOTARY[@]}" --wait 2>&1)" || true
    print -r -- "$out"
    if ! grep -q 'status: Accepted' <<< "$out"; then
        local id="$(awk '/^  id:/ {print $2; exit}' <<< "$out")"
        [[ -n "$id" ]] && xcrun notarytool log "$id" "${NOTARY[@]}" || true
        echo "公証に失敗しました" >&2
        exit 1
    fi
}

MB_RELEASE=1 MB_VERSION="$VERSION" zsh tools/build-app.sh

OUT=build/release
rm -rf "$OUT" && mkdir -p "$OUT"
APP=.build/MuteButton.app

# アプリ単体を公証してステープルする（アップデート時に DMG から取り出したアプリもオフラインで検証できる）。
ditto -c -k --keepParent "$APP" "$OUT/MuteButton.zip"
notarize "$OUT/MuteButton.zip"
xcrun stapler staple "$APP"
rm "$OUT/MuteButton.zip"

STAGE="$OUT/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/MuteButton.app"
ln -s /Applications "$STAGE/Applications"
DMG="$OUT/MuteButton-$VERSION.dmg"
hdiutil create -volname "MuteButton $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"
IDENTITY="${MUTEBUTTON_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
codesign --sign "$IDENTITY" --timestamp "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"
echo "created $DMG"

if [[ "$PUBLISH" == --publish ]]; then
    git tag -a "v$VERSION" -m "MuteButton $VERSION"
    git push origin "v$VERSION"
    gh release create "v$VERSION" "$DMG" --title "MuteButton $VERSION" --notes "$(release_notes)" --generate-notes
fi
