#!/bin/bash
set -euo pipefail
umask 077
: "${IOS_P12:?Missing IOS_P12}" "${IOS_P12_PASSWORD:?Missing IOS_P12_PASSWORD}" "${IOS_PROFILE:?Missing IOS_PROFILE}"
: "${RUNNER_TEMP:?}" "${GITHUB_RUN_NUMBER:?}" "${GITHUB_RUN_ATTEMPT:?}"
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "$(uname -s)" == Darwin ]]
source ./distribution.sh
work=$(mktemp -d "$RUNNER_TEMP/lorelia.XXXXXXXX")
keychain="$work/signing.keychain-db"
profile=
cleanup() {
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  if [[ -n "$profile" ]]; then rm -f "$profile"; fi
  rm -rf "$work"
}
trap cleanup EXIT
printf '%s' "$IOS_P12" | base64 -D > "$work/distribution.p12"
printf '%s' "$IOS_PROFILE" | base64 -D > "$work/profile.mobileprovision"
unset IOS_P12 IOS_PROFILE
read_profile "$work/profile.mobileprovision"
folder="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$folder"
[[ ! -e "$folder/$uuid.mobileprovision" ]]
profile="$folder/$uuid.mobileprovision"
cp "$work/profile.mobileprovision" "$profile"
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/distribution.p12" -k "$keychain" -P "$IOS_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
unset IOS_P12_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"
build=$((GITHUB_RUN_NUMBER * 100 + GITHUB_RUN_ATTEMPT))
export_internal_ipa
