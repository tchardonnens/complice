#!/bin/bash
# Builds libsignal's Rust library (libsignal_ffi) for the Mac app, from the same release the iPhone
# app uses, into Packages/LibSignalFfiMac/LibSignalFfi.xcframework. Signal publishes it prebuilt for
# iOS only. Run it once, and again whenever the libsignal version in project.yml changes.
#
# Needs Rust (https://rustup.rs), and from Homebrew: brew install protobuf cmake
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(awk '/LibSignalClient:/{found=1} found && /exactVersion/{print $2; exit}' project.yml)
OUT="$PWD/Packages/LibSignalFfiMac/LibSignalFfi.xcframework"
for tool in cargo rustup protoc cmake; do
  command -v "$tool" >/dev/null || { echo "Missing $tool. Install Rust from https://rustup.rs, then: brew install protobuf cmake" >&2; exit 1; }
done

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
echo "Building libsignal $VERSION for macOS (Apple silicon). This takes a few minutes."
git clone --quiet --depth 1 --branch "v$VERSION" https://github.com/signalapp/libsignal "$WORK/libsignal"
cd "$WORK/libsignal"
rustup toolchain install "$(cat rust-toolchain)" --profile minimal >/dev/null
rustup target add --toolchain "$(cat rust-toolchain)" aarch64-apple-darwin >/dev/null
MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_BUILD_TARGET=aarch64-apple-darwin swift/build_ffi.sh --release

rm -rf "$OUT"
xcodebuild -create-xcframework -library target/aarch64-apple-darwin/release/libsignal_ffi.a -output "$OUT" >/dev/null
echo "Built $OUT. Now run: xcodegen generate"
