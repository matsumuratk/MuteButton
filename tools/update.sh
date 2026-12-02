#!/bin/zsh
# Git の追跡ブランチをもとに MuteButton を更新する。アプリのメニューからも呼ばれる。
#
#   zsh tools/update.sh --check <インストール済みのコミット>  更新の有無を key=value で出力する
#   zsh tools/update.sh --apply <ブランチ>                    早送りで取り込み、ビルドしてインストールする
#
# --check の出力: status=up-to-date|available|ahead|diverged、installed=、remote=、count=、dirty=0|1
set -eu
cd "$(dirname "$0")/.."

# アプリから起動された場合も Homebrew の git 資格情報ヘルパー（gh など）を使えるようにする。
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# 認証が必要な場合に入力待ちで止まらないようにする。
export GIT_TERMINAL_PROMPT=0

mode="${1:-}"
branch="$(git rev-parse --abbrev-ref HEAD)"
if [[ "$branch" == HEAD ]]; then
    echo "error=detached-head" >&2
    exit 2
fi
upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)" || {
    echo "error=no-upstream" >&2
    exit 2
}
remote_name="${upstream%%/*}"

# 追跡対象のファイルに未コミットの変更があるか（未追跡ファイルは対象外）。
dirty() { [[ -n "$(git status --porcelain --untracked-files=no)" ]] && echo 1 || echo 0; }

case "$mode" in
--check)
    installed="${2:?installed commit required}"
    git fetch --quiet "$remote_name"
    remote="$(git rev-parse "$upstream")"
    if [[ "$remote" == "$installed" ]]; then
        result=up-to-date
    elif git merge-base --is-ancestor "$installed" "$remote" 2>/dev/null; then
        result=available
    elif git merge-base --is-ancestor "$remote" "$installed" 2>/dev/null; then
        result=ahead
    else
        result=diverged
    fi
    count=0
    [[ "$result" == available ]] && count="$(git rev-list --count "$installed..$remote")"
    echo "status=$result"
    echo "installed=$installed"
    echo "remote=$remote"
    echo "count=$count"
    echo "dirty=$(dirty)"
    ;;
--apply)
    expected="${2:?branch required}"
    echo "== update started $(date -u +%Y-%m-%dT%H:%M:%SZ) =="
    if [[ "$branch" != "$expected" ]]; then
        echo "error=branch-changed (checkout: $branch, installed: $expected)" >&2
        exit 3
    fi
    if [[ "$(dirty)" == 1 ]]; then
        echo "error=local-changes" >&2
        exit 4
    fi
    git fetch --quiet "$remote_name"
    git merge --ff-only --quiet "$upstream" || {
        echo "error=not-fast-forward" >&2
        exit 5
    }
    echo "updated to $(git rev-parse --short HEAD)"
    # 取り込んだ新しい install.sh で続ける。ビルドに失敗した場合は、実行中のアプリを止めずに終わる。
    exec zsh tools/install.sh
    ;;
*)
    echo "usage: $0 --check <commit> | --apply <branch>" >&2
    exit 64
    ;;
esac
