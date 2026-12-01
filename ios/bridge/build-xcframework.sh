#!/usr/bin/env bash
set -euo pipefail

bridge_dir=$(cd "$(dirname "$0")" && pwd)
out_dir="$bridge_dir/build"
mkdir -p "$out_dir"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.4}"

if command -v rustup >/dev/null 2>&1; then
    rustup_bin_dir=$(dirname "$(rustup which cargo)")
    export PATH="$rustup_bin_dir:$PATH"
fi

targets=(aarch64-apple-ios)
if [ "${INCLUDE_SIMULATOR:-0}" = "1" ]; then
    targets+=(aarch64-apple-ios-sim)
fi

xc_args=()
target_dir="${CARGO_TARGET_DIR:-$bridge_dir/target}"
if [[ "$target_dir" != /* ]]; then target_dir="$PWD/$target_dir"; fi
for target in "${targets[@]}"; do
    echo "Building ac_bridge for $target..."
    cargo build --locked --lib --manifest-path "$bridge_dir/Cargo.toml" --release --target "$target"
    xc_args+=(-library "$target_dir/$target/release/libac_bridge.a" -headers "$bridge_dir/include")
done

rm -rf "$out_dir/ACBridge.xcframework"
xcodebuild -create-xcframework "${xc_args[@]}" -output "$out_dir/ACBridge.xcframework"
echo "Built $out_dir/ACBridge.xcframework"
