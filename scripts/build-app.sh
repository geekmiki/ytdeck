#!/bin/zsh
# Builds YTDeck.app into ./build. Needs only the Xcode Command Line Tools.
#   scripts/build-app.sh          release build
#   scripts/build-app.sh --open   build and launch
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/YTDeck"

APP=build/YTDeck.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/YTDeck"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/sponsorblock.lua Resources/miniplayer.lua "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null
echo "Built $PWD/$APP"

if [[ "${1:-}" == "--open" ]]; then
  pkill -x YTDeck 2>/dev/null || true
  open "$APP"
fi
