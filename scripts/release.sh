#!/bin/bash
# Builds a signed, notarized dist/FluidAct.zip that opens on any Mac without a warning.
#
# Needs, once:
#   - A "Developer ID Application" certificate in your keychain (Xcode > Settings > Accounts > Manage Certificates).
#   - Notary credentials saved under a profile name:
#       xcrun notarytool store-credentials fluidact --apple-id <you@example.com> --team-id <TEAMID>
# Then:  FLUIDACT_NOTARY_PROFILE=fluidact scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${FLUIDACT_NOTARY_PROFILE:?Set FLUIDACT_NOTARY_PROFILE to your notarytool profile name}"
IDENTITY="${FLUIDACT_DEVELOPER_ID:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate found." >&2; exit 1; }

FLUIDACT_SIGN_IDENTITY="$IDENTITY" scripts/build.sh
APP=dist/FluidAct.app ZIP=dist/FluidAct.zip
# The hardened runtime and a secure timestamp are required for notarization.
codesign --force --options runtime --timestamp --entitlements Resources/FluidAct.entitlements --sign "$IDENTITY" "$APP"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute --verbose "$APP"
echo "Ready: $ZIP"
