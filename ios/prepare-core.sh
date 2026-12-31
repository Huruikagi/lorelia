#!/bin/bash
# Build the same API for the host (code generation), device and local simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
export CARGO_TARGET_DIR="$PWD/target"
export IPHONEOS_DEPLOYMENT_TARGET=17.4
out="$PWD/ios/Generated"
mkdir -p "$out/iphoneos" "$out/iphonesimulator" "$out/Headers"

case "$(uname -m)" in
    arm64) sim=aarch64-apple-ios-sim ;;
    x86_64) sim=x86_64-apple-ios ;;
    *) echo "Unsupported Mac architecture" >&2; exit 1 ;;
esac

rustup target add aarch64-apple-ios
if [[ "${1:-all}" != device ]]; then
    rustup target add "$sim"
fi
cargo build --locked --features bindgen --bin uniffi-bindgen --lib
"$CARGO_TARGET_DIR/debug/uniffi-bindgen" generate "$CARGO_TARGET_DIR/debug/liblorelia_core.dylib" \
    --language swift --out-dir "$out" --no-format
mv "$out/lorelia_coreFFI.h" "$out/Headers/"
mv "$out/lorelia_coreFFI.modulemap" "$out/Headers/module.modulemap"

build_core() {
    cargo rustc --locked --lib --release --target "$1" --crate-type staticlib
    cp "$CARGO_TARGET_DIR/$1/release/liblorelia_core.a" "$out/$2/"
}

build_core aarch64-apple-ios iphoneos
if [[ "${1:-all}" != device ]]; then
    build_core "$sim" iphonesimulator
fi
