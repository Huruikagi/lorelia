#!/bin/bash
# Called from mac.ps1 on a trusted main snapshot. Local keys stay on this Mac.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$HOME/Library/Caches/lorelia-ios/bin:/opt/homebrew/bin:$PATH"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[[ $(uname -s) == Darwin && -z "${GITHUB_ACTIONS:-}" ]]
source ./distribution.sh
action=${1:-preflight}
version=${2:-}
build=${3:-}
config="$HOME/.config/lorelia"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
export RUNNER_TEMP
RUNNER_TEMP=$(mktemp -d "${TMPDIR:-/tmp}/lorelia-release.XXXXXXXX")
trap 'rm -rf "$RUNNER_TEMP"' EXIT
work="$RUNNER_TEMP/archive"
mkdir "$work"

check_signing() {
    local profile_id
    [[ -f "$config/profile-uuid" ]] || { echo 'Missing profile-uuid' >&2; return 1; }
    profile_id=$(cat "$config/profile-uuid")
    [[ "$profile_id" =~ ^[A-Fa-f0-9-]{36}$ ]] || return 1
    read_profile "$profiles/$profile_id.mobileprovision"
    [[ "$uuid" == "$profile_id" ]]
    python3 mac-keychain.py bash -euo pipefail -c '
        source ./distribution.sh
        team=$1; uuid=$2; work=$3; build=$4
        security find-identity -v -p codesigning | grep -F "Apple Distribution:" | grep -F "($team)" >/dev/null ||
            { echo "No Apple Distribution identity for the selected team" >&2; exit 1; }
        if [[ $5 != preflight ]]; then export_internal_ipa; fi
    ' lorelia "$team" "$uuid" "$work" "$build" "$action"
}

check_api() {
    [[ -f "$config/key-id" && -f "$config/issuer-id" ]] || { echo 'Missing key-id or issuer-id' >&2; return 1; }
    APPLE_API_KEY=$(cat "$config/key-id")
    APPLE_API_ISSUER=$(cat "$config/issuer-id")
    [[ "$APPLE_API_KEY" =~ ^[A-Z0-9]+$ && "$APPLE_API_ISSUER" =~ ^[A-Fa-f0-9-]{36}$ ]]
    keyfile="$config/AuthKey_$APPLE_API_KEY.p8"
    [[ -f "$keyfile" && ! -L "$keyfile" && -O "$keyfile" && $(stat -f %Lp "$keyfile") =~ ^[46]00$ ]] ||
        { echo 'Expected a private AuthKey file (mode 600 or 400)' >&2; return 1; }
}

case "$action" in
    preflight)
        xcodebuild -version
        xcrun --find altool
        node --test internal-test.spec.mjs </dev/null
        missing=0
        if [[ -f "$config/profile-uuid" ]]; then check_signing; echo 'Signing profile and identity found'
        else echo 'Local signing not configured (profile-uuid)'; missing=1; fi
        if [[ -f "$config/key-id" && -f "$config/issuer-id" ]]; then check_api; echo 'App Store Connect key file found'
        else echo 'App Store Connect not configured (key-id, issuer-id)'; missing=1; fi
        if (( missing )); then echo 'NOT READY for local distribution'; exit 2; fi
        echo 'Local configuration present. No signing or Apple API request made.'
        exit 0 ;;
    sign|validate|upload|status|distribute) ;;
    *) echo 'Unknown release action' >&2; exit 1 ;;
esac
[[ "$build" =~ ^[1-9][0-9]*$ && "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ $(awk -F'"' '/MARKETING_VERSION:/ { print $2 }' project.yml) == "$version" ]] ||
    { echo 'Unexpected marketing version' >&2; exit 1; }
if [[ "$action" != sign ]]; then check_api; fi
case "$action" in
    sign|validate|upload)
        # Leave the SSH input for the keychain helper and do not unlock during tests.
        bash mac-check.sh </dev/null
        check_signing
        if [[ "$action" == sign ]]; then exit 0; fi
        MODE="$action" APPLE_API_KEY="$APPLE_API_KEY" APPLE_API_ISSUER="$APPLE_API_ISSUER" \
            APPLE_API_KEY_CONTENT="$(cat "$keyfile")" bash upload.sh ;;
    status|distribute)
        node --test internal-test.spec.mjs
        publish=false
        if [[ "$action" == distribute ]]; then publish=true; fi
        VERSION="$version" BUILD_NUMBER="$build" DISTRIBUTE="$publish" \
            APPLE_API_KEY="$APPLE_API_KEY" APPLE_API_ISSUER="$APPLE_API_ISSUER" \
            APPLE_API_KEY_CONTENT="$(cat "$keyfile")" node internal-test.mjs ;;
esac
