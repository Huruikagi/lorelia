#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export HOMEBREW_NO_AUTO_UPDATE=1
command -v xcodegen >/dev/null || brew install xcodegen
xcodebuild -version
xcodegen --version
swift icon.swift
xcodegen generate
