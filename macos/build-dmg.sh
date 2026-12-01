#!/usr/bin/env bash
set -euo pipefail

macos_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$macos_dir/.." && pwd)
"$macos_dir/build-app.sh"
app="$macos_dir/build/A Console.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
build_number=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")
stage=$(mktemp -d -t a-console-dmg)
trap 'rm -rf "$stage"' EXIT

arch=$(lipo -archs "$app/Contents/MacOS/UnRealConsole")
sdk=$(xcrun --sdk macosx --show-sdk-path)
installer_app="$stage/安装 A Console.app"
mkdir -p "$installer_app/Contents/MacOS" "$installer_app/Contents/Resources/Payload"
xcrun swiftc -O -parse-as-library -target "$arch-apple-macos14.0" -sdk "$sdk" \
    "$macos_dir/Tools/InstallerApp.swift" -o "$installer_app/Contents/MacOS/AConsoleInstaller"
chmod 755 "$installer_app/Contents/MacOS/AConsoleInstaller"
cp "$app/Contents/Resources/AConsole.icns" "$installer_app/Contents/Resources/AConsole.icns"
icon_name_entry=''
if [ -f "$app/Contents/Resources/Assets.car" ]; then
    cp "$app/Contents/Resources/Assets.car" "$installer_app/Contents/Resources/Assets.car"
    icon_name_entry='<key>CFBundleIconName</key><string>AConsole</string>'
fi
ditto "$app" "$installer_app/Contents/Resources/Payload/A Console.app"
cat > "$installer_app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>安装 A Console</string>
  <key>CFBundleDisplayName</key><string>安装 A Console</string>
  <key>CFBundleIdentifier</key><string>com.unreal.console.installer</string>
  <key>CFBundleExecutable</key><string>AConsoleInstaller</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build_number</string>
  <key>CFBundleIconFile</key><string>AConsole</string>
  $icon_name_entry
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
"$app/Contents/Resources/python/bin/python3" "$root/tools/verify_public_bundle.py" "$installer_app"

codesign --force --sign - "$installer_app"
codesign --verify --strict "$installer_app"
codesign --verify --strict "$installer_app/Contents/Resources/Payload/A Console.app"
rm -rf "$macos_dir/build/安装 A Console.app"
ditto "$installer_app" "$macos_dir/build/安装 A Console.app"

link="$stage/GitHub Repository"
cat > "$link" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>URL</key><string>https://github.com/Seisen8783/A-Console</string>
</dict></plist>
PLIST
swift "$root/tools/icon/set_repository_icon.swift" "$link"
SetFile -t ilht -c MACS "$link"
mkdir -p "$root/dist"
dmg="$root/dist/A-Console-$version-macOS.dmg"
rm -f "$dmg"
"$macos_dir/build/uv" --no-config tool run --from dmgbuild==1.6.7 dmgbuild -s "$macos_dir/dmg-settings.py" \
    -D "installer=$installer_app" -D "repository=$link" "A Console $version" "$dmg"
hdiutil verify "$dmg"
printf '%s\n' "$dmg"
