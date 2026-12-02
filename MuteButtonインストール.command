#!/bin/zsh
# ダブルクリックで MuteButton をビルドしてインストールする。
# このフォルダ（Git のクローン）が以後のアップデートの取得元になる。
set -eu
cd "$(dirname "$0")"

echo "== MuteButton インストーラー =="
echo "取得元: $PWD"
echo

if ! xcrun --find swift >/dev/null 2>&1; then
    echo "Swift のツールチェーンが見つかりません。Xcode またはコマンドライン・デベロッパツールをインストールしてから、もう一度実行してください。"
    xcode-select --install 2>/dev/null || true
    exit 1
fi
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    echo "注意: このフォルダは Git のクローンではないため、アップデート機能は使えません。"
    echo "  git clone https://github.com/matsumuratk/MuteButton.git でクローンしたフォルダから実行すると使えます。"
    echo
fi

if ! defaults read jp.ex-ture.MuteButton autoUpdate >/dev/null 2>&1; then
    read "answer?自動アップデートを有効にしますか？ 会議に参加していないときに更新して再起動します [y/N] "
    if [[ "$answer" == [yY]* ]]; then
        defaults write jp.ex-ture.MuteButton autoUpdate -bool true
    else
        defaults write jp.ex-ture.MuteButton autoUpdate -bool false
    fi
fi

zsh tools/install.sh

cat <<'EOF'

== インストールが完了しました ==
次の手順:
  1. システム設定の「プライバシーとセキュリティ」で、~/Applications/MuteButton.app に
     「入力監視」と「アクセシビリティ」を許可する（メニューから設定画面を開けます）
  2. 許可したら、メニューの「ボタン入力を再接続」を選ぶか、アプリを再起動する
  3. AB Shutter3 を Bluetooth でペアリングする
アップデートは、メニューの「アップデート」から確認・インストールできます。
EOF
