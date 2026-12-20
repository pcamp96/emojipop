#!/bin/bash
# Builds, tests, signs, notarizes and packages EmojiPop for macOS into macos/dist/EmojiPop.dmg.
#
#   scripts/release-mac.sh
#   scripts/release-mac.sh --publish notes.md    # build, then ship the whole release (Mac and Windows)
#
# --publish ships version X (macos/VERSION, which must equal the Windows version in Cargo.toml) from the
# pushed HEAD of main: it tags vX, creates a draft GitHub release with notes.md and the DMG, runs the
# Release Windows workflow (.github/workflows/release-windows.yml) to build, sign and attach the Windows
# files, publishes the release once all four files are there, and bumps docs/version.json so the apps'
# update check offers it. If any step fails the release stays a draft and nobody is notified.
#
# Signing uses the first "Developer ID Application" identity in the keychain (or SIGN_IDENTITY).
# Notarization uses one of:
#   NOTARY_PROFILE=<name>   a keychain profile from `xcrun notarytool store-credentials <name>`
#                           (default name: emojipop-notary)
#   NOTARY_KEY_PATH=AuthKey_XXXX.p8 NOTARY_KEY_ID=XXXX NOTARY_ISSUER=<uuid>   an App Store Connect API key
# SKIP_NOTARIZE=1 builds a signed but un-notarized DMG (Gatekeeper will warn on other Macs).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)

NOTES=""
if [[ "${1:-}" == "--publish" ]]; then
  NOTES=$(cd "$(dirname "${2:?--publish needs a release notes file}")" && pwd)/$(basename "$2")
  [[ -s "$NOTES" ]] || { echo "Release notes $NOTES are missing or empty." >&2; exit 1; }
elif [[ $# -gt 0 ]]; then
  echo "Usage: scripts/release-mac.sh [--publish notes.md]" >&2
  exit 1
fi

cd "$ROOT/macos"

VERSION=$(tr -d '[:space:]' < VERSION)
APP=build/EmojiPop.app
DMG=dist/EmojiPop.dmg
NOTARY_PROFILE=${NOTARY_PROFILE:-emojipop-notary}
TAG="v$VERSION"

# Everything --publish needs is checked before the long build, so it can't fail halfway for these.
if [[ -n "$NOTES" ]]; then
  [[ "${SKIP_NOTARIZE:-}" != 1 ]] || { echo "--publish needs a notarized build (unset SKIP_NOTARIZE)." >&2; exit 1; }
  command -v gh >/dev/null || { echo "--publish needs the GitHub CLI (gh)." >&2; exit 1; }
  gh auth status >/dev/null 2>&1 || { echo "gh is not signed in: gh auth login" >&2; exit 1; }
  win_version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)
  [[ "$win_version" == "$VERSION" ]] ||
    { echo "macos/VERSION is $VERSION but Cargo.toml is $win_version: one release ships both, bump them together." >&2; exit 1; }
  [[ "$(git -C "$ROOT" branch --show-current)" == main ]] || { echo "--publish releases from main." >&2; exit 1; }
  [[ -z "$(git -C "$ROOT" status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
  git -C "$ROOT" fetch -q origin main
  [[ "$(git -C "$ROOT" rev-parse HEAD)" == "$(git -C "$ROOT" rev-parse origin/main)" ]] ||
    { echo "HEAD isn't what's on origin/main: push (or pull) first." >&2; exit 1; }
  ! git -C "$ROOT" ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null ||
    { echo "$TAG already exists on GitHub." >&2; exit 1; }
  ! gh release view "$TAG" >/dev/null 2>&1 || { echo "A release for $TAG already exists." >&2; exit 1; }
  gh workflow view release-windows.yml >/dev/null || { echo "The Release Windows workflow isn't on GitHub." >&2; exit 1; }
fi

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

[[ -n "$NOTES" ]] || exit 0

echo "==> Draft release $TAG"
git -C "$ROOT" tag "$TAG"
git -C "$ROOT" push -q origin "refs/tags/$TAG"
gh release create "$TAG" --verify-tag --draft --title "EmojiPop $VERSION" --notes-file "$NOTES" "$DMG"

echo "==> Windows build on GitHub Actions"
before=$(gh run list -w release-windows.yml -L 1 --json databaseId -q '.[0].databaseId // 0')
gh workflow run release-windows.yml --ref main -f tag="$TAG" -f upload=true >/dev/null
run=""
for _ in $(seq 1 30); do
  sleep 4
  run=$(gh run list -w release-windows.yml -L 1 --json databaseId -q '.[0].databaseId // 0')
  [[ "$run" != "$before" ]] && break
  run=""
done
[[ -n "$run" ]] || { echo "The Release Windows run didn't start. The release is still a draft." >&2; exit 1; }
gh run view "$run" --json url -q .url
gh run watch "$run" --exit-status --interval 20 >/dev/null ||
  { echo "Release Windows failed: gh run view $run --log-failed. The release is still a draft." >&2; exit 1; }

assets=$(gh release view "$TAG" --json assets -q '[.assets[].name] | sort | join(" ")')
[[ "$assets" == "EmojiPop-Setup.exe EmojiPop-arm64.exe EmojiPop.dmg EmojiPop.exe" ]] ||
  { echo "Unexpected files on the release: $assets. It is still a draft." >&2; exit 1; }

echo "==> Publish $TAG"
gh release edit "$TAG" --draft=false --latest

echo "==> Update check: docs/version.json"
printf '{"version":"%s"}\n' "$VERSION" > "$ROOT/docs/version.json"
git -C "$ROOT" add docs/version.json
git -C "$ROOT" commit -q -m "Site: announce $VERSION to the update check"
git -C "$ROOT" push -q origin main
echo "==> Released EmojiPop $VERSION: $(gh release view "$TAG" --json url -q .url)"
