#!/bin/bash
# Run from a Mac checkout or the source snapshot sent by mac.ps1.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$HOME/Library/Caches/lorelia-ios/bin:/opt/homebrew/bin:$PATH"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[[ $(uname -s) == Darwin ]]
device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
phones = [d for d in json.load(sys.stdin)["devices"].get("com.apple.CoreSimulator.SimRuntime.iOS-27-3", [])
          if d["name"] == "iPhone 18 Pro"]
if len(phones) != 1:
    sys.exit("Expected exactly one available iPhone 18 Pro on iOS 27.3")
print(phones[0]["udid"])')
echo "iPhone 18 Pro / iOS 27.3 ($device)"
cargo fmt --all --check
cargo test --locked --lib
cargo clippy --locked --lib --tests -- -D warnings
for script in ios/*.sh; do bash -n "$script"; done
if command -v node >/dev/null; then
    node --test ios/internal-test.spec.mjs
else
    echo "Node.js unavailable. Skipping internal distribution tests." >&2
fi

cd ios
bash prepare.sh
common=(-project Lorelia.xcodeproj -scheme Lorelia -derivedDataPath DerivedData "LORELIA_FEATURES=${LORELIA_FEATURES:-}")
sim=("${common[@]}" -destination "platform=iOS Simulator,id=$device")
xcodebuild -quiet "${sim[@]}" build-for-testing
xcrun simctl bootstatus "$device" -b
# Simulator caches outlive this build, including previews gated on build flags.
touch DerivedData/preview-start
xcodebuild "${sim[@]}" -parallel-testing-enabled NO test-without-building
data=$(xcrun simctl get_app_container "$device" com.huruikagi.lorelia data)
mkdir -p DerivedData/previews
for image in "$data"/Library/Caches/wiki-*.png; do
    [[ "$image" -nt DerivedData/preview-start ]] || continue
    cp "$image" DerivedData/previews/
done
if [[ ! -f DerivedData/previews/wiki-default.png ]]; then
    echo "No current default dialogue preview was captured." >&2
    exit 1
fi
xcrun simctl install "$device" DerivedData/Build/Products/Debug-iphonesimulator/Lorelia.app
xcrun simctl launch "$device" com.huruikagi.lorelia
sleep 3
xcrun simctl io "$device" screenshot DerivedData/previews/launch.png
xcodebuild -quiet "${common[@]}" -configuration Release -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO build
python3 verify-build.py DerivedData/Build/Products/Release-iphoneos/Lorelia.app/Info.plist
echo "Mac checks passed."
