#!/usr/bin/env bash
# Builds EmojiPop, signs it with Azure Trusted Signing (via jsign) and verifies the signature.
# Needs: `az login` with the Trusted Signing Certificate Profile Signer role, jsign on PATH,
# and scripts/signing.local.env (see signing.example.env).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
[[ -f "$root/scripts/signing.local.env" ]] && source "$root/scripts/signing.local.env"
: "${AZURE_SIGNING_ENDPOINT:?set AZURE_SIGNING_ENDPOINT}"
: "${AZURE_SIGNING_ACCOUNT:?set AZURE_SIGNING_ACCOUNT}"
: "${AZURE_SIGNING_PROFILE:?set AZURE_SIGNING_PROFILE}"

cd "$root"
cargo test --quiet
cargo build --release --quiet
mkdir -p dist
cp target/release/emojipop.exe dist/EmojiPop.exe

token="$(az account get-access-token --resource https://codesigning.azure.net --query accessToken -o tsv)"
jsign --storetype TRUSTEDSIGNING \
      --keystore "$AZURE_SIGNING_ENDPOINT" \
      --storepass "$token" \
      --alias "$AZURE_SIGNING_ACCOUNT/$AZURE_SIGNING_PROFILE" \
      --tsaurl http://timestamp.acs.microsoft.com/ --tsmode RFC3161 \
      --name "EmojiPop" --replace dist/EmojiPop.exe

powershell -NoProfile -Command "\$s = Get-AuthenticodeSignature 'dist\EmojiPop.exe'; \"\$(\$s.Status): \$(\$s.SignerCertificate.Subject)\"; if (\$s.Status -ne 'Valid') { exit 1 }"
