#!/bin/bash
set -euo pipefail
setup_dir=$(cd "$(dirname "$0")" && pwd)
output_dir="${OUTPUT_DIR:-$setup_dir/dist}"
app="$output_dir/A Console 手机安装助手.app"
if [ ! -d "$app" ]; then
    echo 'Run build-app.sh first.' >&2
    exit 1
fi
stage=$(mktemp -d "$output_dir/.dmg-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/A Console 手机安装助手.app"
ln -s /Applications "$stage/Applications"
cp "$setup_dir/README.md" "$stage/使用说明.md"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
image="$output_dir/A-Console-Mobile-Setup-$version-macOS.dmg"
hdiutil create -ov -format UDZO -volname 'A Console 手机安装助手' -srcfolder "$stage" "$image"
(cd "$output_dir" && shasum -a 256 "$(basename "$image")" > "$(basename "$image").sha256")
echo "$image"
