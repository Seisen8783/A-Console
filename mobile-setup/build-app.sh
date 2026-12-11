#!/bin/bash
set -euo pipefail
setup_dir=$(cd "$(dirname "$0")" && pwd)
repo_dir=$(cd "$setup_dir/.." && pwd)
output_dir="${OUTPUT_DIR:-$setup_dir/dist}"
python_runtime="${PYTHON_RUNTIME:-/Applications/A Console.app/Contents/Resources/python}"
bridge_path="${BRIDGE_PATH:-$repo_dir/ios/bridge/build/ACBridge.xcframework}"
xcodegen_path=$(command -v xcodegen)
if [ ! -x "$python_runtime/bin/python3" ] || [ ! -d "$bridge_path" ]; then
    echo 'Set PYTHON_RUNTIME to a standalone Python with pymobiledevice3 and BRIDGE_PATH to the matching ACBridge.xcframework.' >&2
    exit 1
fi
mkdir -p "$output_dir"
stage=$(mktemp -d "$output_dir/.stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/A Console 手机安装助手.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/bin"
swift "$setup_dir/make_icon.swift" "$stage/Setup.iconset"
iconutil -c icns "$stage/Setup.iconset" -o "$stage/Setup.icns"
xcrun swiftc -target "$(uname -m)-apple-macosx14.0" -parse-as-library -O -framework SwiftUI -framework AppKit \
    "$setup_dir/SetupApp.swift" -o "$app/Contents/MacOS/MobileSetup"
cp "$setup_dir/backend.py" "$setup_dir/config.json" "$setup_dir/README.md" "$app/Contents/Resources/"
cp "$stage/Setup.icns" "$app/Contents/Resources/Setup.icns"
ditto "$repo_dir/ios/licenses" "$app/Contents/Resources/licenses"
cp "$repo_dir/ios/THIRD_PARTY_NOTICES.txt" "$app/Contents/Resources/"
cp "$repo_dir/LICENSE" "$app/Contents/Resources/licenses/A-Console-MIT.txt"
# Keep the bundled generator's license alongside the executable.
xcodegen_license=$(python3 - "$xcodegen_path" <<'PY'
import pathlib, sys
print(pathlib.Path(sys.argv[1]).resolve().parent.parent/'LICENSE')
PY
)
cp "$xcodegen_license" "$app/Contents/Resources/licenses/XcodeGen-MIT.txt"
ditto "$python_runtime" "$app/Contents/Resources/python"
ditto "$bridge_path" "$app/Contents/Resources/ACBridge.xcframework"
cp "$xcodegen_path" "$app/Contents/Resources/bin/xcodegen"
bridge_tree=$(git -C "$repo_dir" rev-parse HEAD:ios/bridge)
source_commit=$(git -C "$repo_dir" rev-parse HEAD)
python3 - "$app" "$bridge_tree" "$source_commit" <<'PY'
import json, pathlib, plistlib, sys
app = pathlib.Path(sys.argv[1])
config_path = app/'Contents/Resources/config.json'
config = json.loads(config_path.read_text())
config['bridgeTree'] = sys.argv[2]
config['bridgeSource'] = 'https://github.com/Seisen8783/A-Console/tree/' + sys.argv[3] + '/ios/bridge'
config_path.write_text(json.dumps(config, ensure_ascii=False, indent=2))
with (app/'Contents/Info.plist').open('wb') as f:
    plistlib.dump({
      'CFBundleExecutable':'MobileSetup', 'CFBundleIdentifier':'com.unreal.console.mobile-setup',
      'CFBundleName':'A Console 手机安装助手', 'CFBundleDisplayName':'A Console 手机安装助手',
      'CFBundlePackageType':'APPL', 'CFBundleShortVersionString':config['setupVersion'], 'CFBundleVersion':'10',
      'CFBundleIconFile':'Setup',
      'LSMinimumSystemVersion':'14.0', 'NSHighResolutionCapable':True,
      'NSHumanReadableCopyright':'A Console',
    }, f)
PY
# A local ad-hoc signature: no personal credentials or profiles are packaged.
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
target="$output_dir/A Console 手机安装助手.app"
rm -rf "$target"
mv "$app" "$target"
echo "$target"
