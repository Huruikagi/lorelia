#!/bin/bash
# Shared by the GitHub runner and the Mac. Neither function changes the keychain search list.
# Both callers export internal-only TestFlight IPAs. Keep this out of normal builds.
export LORELIA_FEATURES=LORELIA_DEBRIEF
bundle=com.huruikagi.lorelia

read_profile() {
    security cms -D -i "$1" -o "$work/profile.plist"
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
}

export_internal_ipa() {
    xcodebuild -quiet -project Lorelia.xcodeproj -scheme Lorelia -configuration Release \
      -destination 'generic/platform=iOS' -archivePath "$work/Lorelia.xcarchive" \
      "LORELIA_FEATURES=${LORELIA_FEATURES:-}" \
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
    python3 verify-build.py "$app/Info.plist"
    [[ $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Info.plist") == "$build" ]]
    cp "$work/export/Lorelia.ipa" "$RUNNER_TEMP/Lorelia.ipa"
    echo "Verified iOS build $build"
}
