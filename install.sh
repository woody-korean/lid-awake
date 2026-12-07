#!/bin/zsh
# Installs the built app into ~/Applications and starts it. Run after build.sh.
set -euo pipefail
SRC=${0:A:h}
APP="$SRC/build/Lid Awake.app"
[[ -d "$APP" ]] || { echo "Build it first: zsh build.sh"; exit 1; }
pkill -f "Lid Awake.app/Contents/MacOS/LidAwake" || true
sleep 1
mkdir -p ~/Applications
rm -rf ~/Applications/"Lid Awake.app"
ditto "$APP" ~/Applications/"Lid Awake.app"
open -a ~/Applications/"Lid Awake.app"
echo "Installed ~/Applications/Lid Awake.app. Look for the cup icon in the menu bar."
