#!/bin/bash
# Sends a file (a zipped app or a disk image) to Apple's notary service and waits for the answer.
# On rejection it prints Apple's log, which names each file that failed and why.
#
#   NOTARY_API_KEY_ID=… NOTARY_API_ISSUER_ID=… scripts/notarize.sh Nab.dmg AuthKey.p8
set -euo pipefail

file="${1:?usage: notarize.sh <file> <App Store Connect API key .p8>}"
key="${2:?usage: notarize.sh <file> <App Store Connect API key .p8>}"
: "${NOTARY_API_KEY_ID:?set NOTARY_API_KEY_ID}"
: "${NOTARY_API_ISSUER_ID:?set NOTARY_API_ISSUER_ID}"

credentials=(--key "$key" --key-id "$NOTARY_API_KEY_ID" --issuer "$NOTARY_API_ISSUER_ID")

result="$(xcrun notarytool submit "$file" "${credentials[@]}" --wait --timeout 1h --output-format plist)"
status="$(plutil -extract status raw -o - - <<< "$result")"
id="$(plutil -extract id raw -o - - <<< "$result")"
echo "Notarization of $(basename "$file"): $status ($id)"

if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$id" "${credentials[@]}" || true
    exit 1
fi
