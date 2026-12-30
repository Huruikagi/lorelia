#!/bin/bash
set -euo pipefail
umask 077
: "${IOS_P12:?Missing IOS_P12}" "${IOS_P12_PASSWORD:?Missing IOS_P12_PASSWORD}" "${IOS_PROFILE:?Missing IOS_PROFILE}"
: "${RUNNER_TEMP:?}" "${GITHUB_RUN_NUMBER:?}" "${GITHUB_RUN_ATTEMPT:?}"
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && "$(uname -s)" == Darwin ]]
bundle=com.huruikagi.lorelia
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
security cms -D -i "$work/profile.mobileprovision" -o "$work/profile.plist"
team=$(/usr/libexec/PlistBuddy -c 'Print TeamIdentifier:0' "$work/profile.plist")
uuid=$(/usr/libexec/PlistBuddy -c 'Print UUID' "$work/profile.plist")
[[ "$uuid" =~ ^[A-Fa-f0-9-]{36}$ && "$team" =~ ^[A-Z0-9]{10}$ ]]
python3 - "$work/profile.plist" "$team.$bundle" <<'PY'
import datetime, plistlib, sys
with open(sys.argv[1], 'rb') as f:
    profile = plistlib.load(f)
entitlements = profile['Entitlements']
if (entitlements.get('application-identifier') != sys.argv[2]
    or 'iOS' not in profile['Platform'] or 'ProvisionedDevices' in profile
    or profile.get('ProvisionsAllDevices') or entitlements.get('get-task-allow')
    or not entitlements.get('beta-reports-active')
    or profile['ExpirationDate'] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)):
    sys.exit('Expected an unexpired Lorelia App Store Connect distribution profile.')
PY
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
xcodebuild -quiet -project Lorelia.xcodeproj -scheme Lorelia -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$work/Lorelia.xcarchive" \
  CURRENT_PROJECT_VERSION="$build" DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Apple Distribution" PROVISIONING_PROFILE_SPECIFIER="$uuid" archive
python3 - "$work/options.plist" "$team" "$bundle" "$uuid" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump(dict(method='app-store-connect', destination='export',
        signingStyle='manual', signingCertificate='Apple Distribution',
        teamID=sys.argv[2], provisioningProfiles={sys.argv[3]:sys.argv[4]},
        testFlightInternalTestingOnly=True, manageAppVersionAndBuildNumber=False), f)
PY
xcodebuild -quiet -exportArchive -archivePath "$work/Lorelia.xcarchive" \
  -exportOptionsPlist "$work/options.plist" -exportPath "$work/export"
ditto -x -k "$work/export/Lorelia.ipa" "$work/unpacked"
app="$work/unpacked/Payload/Lorelia.app"
codesign --verify --deep --strict "$app"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" == "$bundle" ]]
python3 - "$app/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    if plistlib.load(f).get('UIDeviceFamily') != [1]:
        sys.exit('Expected an iPhone-only IPA.')
PY
cp "$work/export/Lorelia.ipa" "$RUNNER_TEMP/Lorelia.ipa"
echo "Verified iOS build $build"
