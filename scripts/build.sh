#!/bin/bash
# Builds dist/FluidAct.app. A real signing identity keeps macOS permissions across rebuilds.
#   --install   also copies it to /Applications, quitting the running copy first
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=dist/FluidAct.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/FluidAct "$APP/Contents/MacOS/FluidAct"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
IDENTITY="${FLUIDACT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -v REVOKED | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  if pgrep -qf "/Applications/FluidAct.app/Contents/MacOS/FluidAct$"; then
    osascript -e 'quit app id "ai.fluidgrids.fluidact"' || true
    for _ in $(seq 1 20); do pgrep -qf "/Applications/FluidAct.app/Contents/MacOS/FluidAct$" || break; sleep 0.5; done
  fi
  rm -rf /Applications/FluidAct.app
  cp -R "$APP" /Applications/FluidAct.app
  echo "Installed /Applications/FluidAct.app"
fi
