#!/bin/bash
set -euo pipefail
umask 077
: "${APPLE_API_KEY:?}" "${APPLE_API_ISSUER:?}" "${APPLE_API_KEY_CONTENT:?}" "${RUNNER_TEMP:?}"
[[ "$MODE" == validate || "$MODE" == upload ]]
[[ "$APPLE_API_KEY" =~ ^[A-Z0-9]+$ && "$APPLE_API_ISSUER" =~ ^[A-Fa-f0-9-]{36}$ ]]
work=$(mktemp -d "$RUNNER_TEMP/lorelia-upload.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir private_keys
printf '%s' "$APPLE_API_KEY_CONTENT" > "private_keys/AuthKey_${APPLE_API_KEY}.p8"
unset APPLE_API_KEY_CONTENT
args=(-f "$RUNNER_TEMP/Lorelia.ipa" --type ios --apiKey "$APPLE_API_KEY" --apiIssuer "$APPLE_API_ISSUER")
xcrun altool --validate-app "${args[@]}"
if [[ "$MODE" == upload ]]; then
  xcrun altool --upload-app "${args[@]}"
fi
