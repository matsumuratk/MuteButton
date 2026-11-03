#!/bin/zsh
set -eu
cd "$(dirname "$0")"
if [[ ! -x .build/ABShutterProbe.app/Contents/MacOS/ABShutterProbe ]]; then
    zsh tools/build-probe.sh
fi
open "$PWD/.build/ABShutterProbe.app"
