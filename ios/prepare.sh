#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tools=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lorelia-tools.XXXXXXXX")
trap 'rm -rf "$tools"' EXIT
xcodebuild -version
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
echo "iPhoneOS SDK $sdk"
if (( ${sdk%%.*} < 27 )); then
  echo "Select Xcode 27 or newer with iOS 27 SDK or later." >&2
  exit 1
fi
bash prepare-core.sh "${1:-all}"
curl --fail --silent --show-error --location --max-time 60 --retry 2 \
  https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip -o "$tools/xcodegen.zip"
echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $tools/xcodegen.zip" | shasum -a 256 -c -
ditto -x -k "$tools/xcodegen.zip" "$tools"
"$tools/xcodegen/bin/xcodegen" --version
echo 'Generating app icon'
swift icon.swift
"$tools/xcodegen/bin/xcodegen" generate
