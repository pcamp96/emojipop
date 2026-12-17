#!/bin/bash
# Builds macos/build/EmojiPop.app: an Apple Silicon (arm64) menu bar app, signed with
# hardened runtime.
#
#   macos/scripts/build-app.sh                 signed with the first "Developer ID Application" identity
#   SIGN_IDENTITY="Developer ID Application: …" macos/scripts/build-app.sh
#   UNSIGNED=1 macos/scripts/build-app.sh      ad-hoc signature (CI, quick local builds)
#   TESTDRIVER=1 macos/scripts/build-app.sh    adds the end-to-end test hooks (never ship this)
set -euo pipefail
cd "$(dirname "$0")/.."
MACOS_DIR=$(pwd)
ROOT=$(cd .. && pwd)

VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=${BUILD_NUMBER:-$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)}
APP="$MACOS_DIR/build/EmojiPop.app"

flags=(-c release --arch arm64 --product EmojiPop)
if [[ "${TESTDRIVER:-}" == 1 ]]; then
  flags+=(-Xswiftc -DEMOJIPOP_TESTDRIVER)
  echo "==> Test build: includes the end-to-end test driver"
fi

echo "==> Building EmojiPop $VERSION ($BUILD), arm64"
swift build "${flags[@]}"
BIN_DIR=$(swift build "${flags[@]}" --show-bin-path)

rm -rf build/EmojiPop.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/EmojiPop" "$APP/Contents/MacOS/EmojiPop"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
# The same emoji list the Windows app embeds.
cp "$ROOT/data/emoji.json" "$ROOT/data/GEMOJI-LICENSE" "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE"
swift scripts/make_icns.swift "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Every Mach-O in the bundle must be arm64 only.
while IFS= read -r f; do
  if file "$f" | grep -q "Mach-O"; then
    archs=$(lipo -archs "$f")
    echo "$f: $archs"
    [[ "$archs" == "arm64" ]] || { echo "Expected arm64 only: $f" >&2; exit 1; }
  fi
done < <(find "$APP" -type f)

if [[ "${UNSIGNED:-}" == 1 ]]; then
  echo "==> Ad-hoc signing"
  codesign --force --options runtime --entitlements Resources/EmojiPop.entitlements --sign - "$APP"
else
  IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}
  if [[ -z "$IDENTITY" ]]; then
    echo "No Developer ID Application identity found. Set SIGN_IDENTITY or use UNSIGNED=1." >&2
    exit 1
  fi
  echo "==> Signing with: $IDENTITY"
  ts=--timestamp
  [[ "${TESTDRIVER:-}" == 1 ]] && ts=--timestamp=none
  codesign --force --options runtime $ts --entitlements Resources/EmojiPop.entitlements --sign "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"
echo "==> $APP"
