#!/bin/zsh
# Packages YTDeck for /Applications.
#   scripts/package.sh            build, then make build/YTDeck-<version>.dmg (drag to Applications)
#   scripts/package.sh --install  also copy into /Applications and launch it from there
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh
APP=build/YTDeck.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

# Disk image with the app and an Applications shortcut, so it can be dragged across.
STAGE=build/dmg
DMG=build/YTDeck-$VERSION.dmg
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/YTDeck.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "YTDeck $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Disk image: $PWD/$DMG"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x YTDeck 2>/dev/null || true
  sleep 0.5
  rm -rf /Applications/YTDeck.app
  ditto "$APP" /Applications/YTDeck.app
  # Register with Launch Services so Spotlight and Launchpad pick it up straight away.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/YTDeck.app
  echo "Installed /Applications/YTDeck.app"
  open /Applications/YTDeck.app
fi
