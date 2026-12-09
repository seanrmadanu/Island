#!/bin/bash
# Makes build/Island-<version>.dmg: Island.app plus a shortcut to Applications, ready to hand to someone.
#
#   scripts/package.sh                  sign with whatever ./build.sh finds (fine for your own Macs)
#   SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=island scripts/package.sh
#                                       sign for distribution, with the hardened runtime, then notarize and staple,
#                                       so it opens on anyone's Mac with no warning. Needs the Apple Developer Program;
#                                       make the profile once with: xcrun notarytool store-credentials island
#
# Without Developer ID, people opening it the first time get "Apple could not verify…": they go to System Settings ›
# Privacy & Security and press Open Anyway (the README says how).
set -euo pipefail
cd "$(dirname "$0")/.."

./build.sh
APP="build/Island.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)

if [[ "${SIGN_IDENTITY:-}" == Developer\ ID* ]]; then
  echo "Signing for distribution (hardened runtime)…"
  xattr -cr "$APP"
  codesign --force --options runtime --timestamp --entitlements Resources/Island.entitlements --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --strict --verbose=1 "$APP"
fi

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="build/Island-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Island" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  [[ "${SIGN_IDENTITY:-}" == Developer\ ID* ]] && codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
  echo "Notarizing (a few minutes)…"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl -a -t open --context context:primary-signature -v "$DMG"
fi
echo "Made $DMG"
