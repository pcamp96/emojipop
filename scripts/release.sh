#!/usr/bin/env bash
# Builds EmojiPop and its installer, signs both with Azure Trusted Signing (via jsign),
# and verifies the signatures. Output: dist/EmojiPop.exe (x64), dist/EmojiPop-arm64.exe and dist/EmojiPop-Setup.exe (installs either).
# Needs: `az login` with the Trusted Signing Certificate Profile Signer role, Java,
# the jsign jar (JSIGN_JAR, default ~/.local/share/jsign/jsign-7.6.jar), Inno Setup 6,
# and scripts/signing.local.env (see signing.example.env).
# UNSIGNED=1 builds without signing, for contributors.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
# shellcheck source=/dev/null
[[ -f scripts/signing.local.env ]] && source scripts/signing.local.env

version="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
iscc="${ISCC:-$LOCALAPPDATA/Programs/Inno Setup 6/ISCC.exe}"
[[ -x "$iscc" ]] || iscc="/c/Program Files (x86)/Inno Setup 6/ISCC.exe"
[[ -x "$iscc" ]] || { echo "Inno Setup 6 not found: winget install JRSoftware.InnoSetup" >&2; exit 1; }

cargo test --quiet
cargo build --release --quiet
mkdir -p dist
cp target/release/emojipop.exe dist/EmojiPop.exe

# Native Windows on ARM build. Cross-compiled here when the Visual Studio "MSVC ARM64 build tools"
# are installed (plus `rustup target add aarch64-pc-windows-msvc`); otherwise taken from the
# Windows workflow's arm64 job for this exact commit, which builds and tests it on an ARM runner.
if cargo build --release --quiet --target aarch64-pc-windows-msvc 2>/dev/null; then
  cp target/aarch64-pc-windows-msvc/release/emojipop.exe dist/EmojiPop-arm64.exe
else
  sha="$(git rev-parse HEAD)"
  [[ -z "$(git status --porcelain -- src Cargo.toml Cargo.lock build.rs app.rc app.manifest data)" ]]     || { echo "No local ARM64 toolchain, and the source differs from $sha: commit and push first" >&2; exit 1; }
  run="$(gh run list --workflow windows.yml --commit "$sha" --status success --json databaseId -q '.[0].databaseId')"
  [[ -n "$run" ]] || { echo "No successful Windows workflow run for $sha yet (push, then wait for CI)" >&2; exit 1; }
  rm -rf target/ci-arm64
  gh run download "$run" -n EmojiPop-arm64-unsigned -D target/ci-arm64
  cp target/ci-arm64/emojipop.exe dist/EmojiPop-arm64.exe
  echo "Using CI's arm64 build from run $run"
fi

if [[ "${UNSIGNED:-}" == 1 ]]; then
  MSYS2_ARG_CONV_EXCL="*" "$iscc" -Q "/DAppVersion=$version" installer/emojipop.iss
  echo "Built unsigned dist/EmojiPop.exe, dist/EmojiPop-arm64.exe and dist/EmojiPop-Setup.exe ($version)"
  exit 0
fi

: "${AZURE_SIGNING_ENDPOINT:?set AZURE_SIGNING_ENDPOINT}"
: "${AZURE_SIGNING_ACCOUNT:?set AZURE_SIGNING_ACCOUNT}"
: "${AZURE_SIGNING_PROFILE:?set AZURE_SIGNING_PROFILE}"
jar="${JSIGN_JAR:-$HOME/.local/share/jsign/jsign-7.6.jar}"
[[ -f "$jar" ]] || { echo "jsign jar not found at $jar" >&2; exit 1; }
jar_win="$(cygpath -w "$jar" 2>/dev/null || echo "$jar")"
token="$(az account get-access-token --resource https://codesigning.azure.net --query accessToken -o tsv)"
sign_args="--storetype TRUSTEDSIGNING --keystore $AZURE_SIGNING_ENDPOINT --storepass $token --alias $AZURE_SIGNING_ACCOUNT/$AZURE_SIGNING_PROFILE --tsaurl http://timestamp.acs.microsoft.com/ --tsmode RFC3161 --name EmojiPop --replace"

# shellcheck disable=SC2086
java -jar "$jar" $sign_args dist/EmojiPop.exe dist/EmojiPop-arm64.exe
# Inno Setup signs the installer and its uninstaller with this command ($f is the file).
MSYS2_ARG_CONV_EXCL="*" "$iscc" -Q "/DAppVersion=$version" /DSIGN "/Ssigntool=java -jar \$q$jar_win\$q $sign_args \$f" installer/emojipop.iss

for f in dist/EmojiPop.exe dist/EmojiPop-arm64.exe dist/EmojiPop-Setup.exe; do
  powershell -NoProfile -Command "\$s = Get-AuthenticodeSignature '$f'; \"$f \$(\$s.Status): \$(\$s.SignerCertificate.Subject)\"; if (\$s.Status -ne 'Valid') { exit 1 }"
done
# The update check reads this file; it goes live with the push that goes out with the GitHub release.
printf '{"version":"%s"}\n' "$version" > docs/version.json
echo "Built and signed EmojiPop $version (docs/version.json updated)"
