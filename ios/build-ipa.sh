#!/usr/bin/env bash
set -euo pipefail

ios_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$ios_dir/.." && pwd)
dist_dir="${DIST_DIR:-$repo_root/dist}"
mkdir -p "$dist_dir"

rebuild_bridge="${REBUILD_BRIDGE:-0}"
for arg in "$@"; do
    case "$arg" in
        --rebuild-bridge)
            rebuild_bridge=1
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            echo "Usage: $0 [--rebuild-bridge]" >&2
            exit 1
            ;;
    esac
done

xcframework_path="$ios_dir/bridge/build/ACBridge.xcframework"
if [ "$rebuild_bridge" = "1" ] || [ ! -d "$xcframework_path" ]; then
    "$ios_dir/bridge/build-xcframework.sh"
fi

if ! command -v xcodegen >/dev/null 2>&1; then
    echo "xcodegen is required to generate AConsoleMobile.xcodeproj (brew install xcodegen)." >&2
    exit 1
fi

version="${IOS_APP_VERSION:-}"
if [ -z "$version" ]; then
    version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ios_dir/AConsoleMobile/Resources/Info.plist")
fi

xcodegen generate --spec "$ios_dir/project.yml" --project "$ios_dir"

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/aconsole-mobile-ipa.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

derived_dir="$work_dir/DerivedData"
xcodebuild \
    -project "$ios_dir/AConsoleMobile.xcodeproj" \
    -scheme AConsoleMobile \
    -sdk iphoneos \
    -configuration Release \
    -derivedDataPath "$derived_dir" \
    MARKETING_VERSION="$version" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    build

app_bundle="$derived_dir/Build/Products/Release-iphoneos/A Console Mobile.app"
if [ ! -d "$app_bundle" ]; then
    echo "Expected app bundle not found at: $app_bundle" >&2
    exit 1
fi

stage_dir="$work_dir/stage"
mkdir -p "$stage_dir/Payload"
cp -R "$app_bundle" "$stage_dir/Payload/A Console Mobile.app"

ipa_name="A-Console-Mobile-${version}-unsigned.ipa"
ipa_path="$dist_dir/$ipa_name"
rm -f "$ipa_path" "$ipa_path.sha256"

(
    cd "$stage_dir"
    zip -qry "$ipa_path" Payload
)

sha=$(shasum -a 256 "$ipa_path" | awk '{print $1}')
printf "%s  %s\n" "$sha" "$ipa_name" > "$ipa_path.sha256"

echo "Built unsigned IPA: $ipa_path"
echo "SHA-256: $sha"
