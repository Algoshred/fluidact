#!/bin/bash
# Builds dist/FluidAct.app. A real signing identity keeps macOS permissions across rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=dist/FluidAct.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/FluidAct "$APP/Contents/MacOS/FluidAct"
cp Resources/Info.plist "$APP/Contents/Info.plist"
IDENTITY="${FLUIDACT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -v REVOKED | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
# --install copies it to Applications, so it can be opened from Launchpad and Spotlight.
if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/FluidAct.app
  cp -R "$APP" /Applications/FluidAct.app
  echo "Installed /Applications/FluidAct.app"
fi
