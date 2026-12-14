#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export RUSTUP_TOOLCHAIN=1.93.1
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --target aarch64-apple-ios
cargo test --locked
python3 notices.py "$1/Notices.txt"
export CARGO_TARGET_DIR="$1/rust"
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$PWD=/rp --remap-path-prefix=$1=/out"
# Native compilation does not inherit rustc path remapping.
export CFLAGS_aarch64_apple_ios="-ffile-prefix-map=$HOME=/build -ffile-prefix-map=$PWD=/rp -ffile-prefix-map=$1=/out"
export IPHONEOS_DEPLOYMENT_TARGET=16.0
cargo build --locked --release --target aarch64-apple-ios
cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libarca_rp.a" "$1/"
