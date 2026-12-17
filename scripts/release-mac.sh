#!/bin/bash
# Builds, tests, signs, notarizes and packages EmojiPop for macOS into macos/dist/EmojiPop.dmg.
#
#   scripts/release-mac.sh
#
# Signing uses the first "Developer ID Application" identity in the keychain (or SIGN_IDENTITY).
# Notarization uses one of:
#   NOTARY_PROFILE=<name>   a keychain profile from `xcrun notarytool store-credentials <name>`
#                           (default name: emojipop-notary)
#   NOTARY_KEY_PATH=AuthKey_XXXX.p8 NOTARY_KEY_ID=XXXX NOTARY_ISSUER=<uuid>   an App Store Connect API key
# SKIP_NOTARIZE=1 builds a signed but un-notarized DMG (Gatekeeper will warn on other Macs).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT/macos"

VERSION=$(tr -d '[:space:]' < VERSION)
APP=build/EmojiPop.app
DMG=dist/EmojiPop.dmg
NOTARY_PROFILE=${NOTARY_PROFILE:-emojipop-notary}

notary_args=()
if [[ "${SKIP_NOTARIZE:-}" != 1 ]]; then
  if [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    notary_args=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?NOTARY_KEY_ID}" --issuer "${NOTARY_ISSUER:?NOTARY_ISSUER}")
  elif xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    notary_args=(--keychain-profile "$NOTARY_PROFILE")
  else
    echo "No notarization credentials: keychain profile '$NOTARY_PROFILE' not found and NOTARY_KEY_PATH unset." >&2
    echo "Create one with: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <id> --team-id 7YRDJ7AV9J" >&2
    echo "or rerun with SKIP_NOTARIZE=1 for a signed, un-notarized DMG." >&2
    exit 1
  fi
fi

echo "==> Tests"
swift test

echo "==> App"
TESTDRIVER= scripts/build-app.sh
if strings "$APP/Contents/MacOS/EmojiPop" | grep -q 'EmojiPop.test.command'; then
  echo "The release binary contains the test driver; refusing to package it." >&2
  exit 1
fi

notarize() {
  echo "==> Notarizing $1"
  xcrun notarytool submit "$1" "${notary_args[@]}" --wait --timeout 30m
}

if [[ ${#notary_args[@]} -gt 0 ]]; then
  ditto -c -k --keepParent "$APP" build/EmojiPop-notarize.zip
  notarize build/EmojiPop-notarize.zip
  xcrun stapler staple "$APP"
  rm -f build/EmojiPop-notarize.zip
fi

echo "==> DMG"
rm -rf build/dmg
mkdir -p build/dmg dist
ditto "$APP" build/dmg/EmojiPop.app
ln -s /Applications build/dmg/Applications
rm -f dist/EmojiPop.dmg
hdiutil create -volname "EmojiPop $VERSION" -srcfolder build/dmg -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf build/dmg
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

if [[ ${#notary_args[@]} -gt 0 ]]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
fi

echo "==> Verify"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --verify --verbose=2 "$DMG"
if [[ ${#notary_args[@]} -gt 0 ]]; then
  xcrun stapler validate "$APP"
  xcrun stapler validate "$DMG"
  spctl -a -vv -t exec "$APP"
  spctl -a -vv -t open --context context:primary-signature "$DMG"
else
  echo "Not notarized (SKIP_NOTARIZE=1). Gatekeeper assessment:"
  spctl -a -vv -t exec "$APP" || true
  spctl -a -vv -t open --context context:primary-signature "$DMG" || true
fi
shasum -a 256 "$DMG"
echo "==> $ROOT/macos/$DMG"
