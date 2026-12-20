#!/bin/bash
# Builds a separate distribution copy. Only --notarize sends the signed app to Apple.
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mode=${1:---sign}
case "$mode" in
    --local) signing=(--sign - --timestamp=none);;
    --sign|--notarize)
        : "${DEVELOPER_ID_APPLICATION:?请指定 Developer ID Application 证书名称或指纹}"
        signing=(--sign "$DEVELOPER_ID_APPLICATION" --timestamp)
        if [[ $mode == --notarize ]]; then
            : "${NOTARY_PROFILE:?请设置 notarytool 钥匙串配置名}"
        fi;;
    *) echo "用法 ./release.sh [--local|--sign|--notarize]" >&2; exit 2;;
esac
base="${RELEASE_ROOT:-$PWD/dist}"
mkdir -p "$base"
out=$(mktemp -d "$base/DropForge.XXXXXXXX")
export APP_PATH="$out/DropForge.app"
./build.sh
helpers="$APP_PATH/Contents/Helpers"
for tool in 7zz cwebp; do
    codesign --force --options runtime "${signing[@]}" "$helpers/$tool"
done
codesign --force --options runtime "${signing[@]}" --entitlements Worker.entitlements "$helpers/ForgeWorker"
codesign --force --options runtime "${signing[@]}" "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
if [[ $mode != --local ]]; then
    codesign -dv --verbose=4 "$APP_PATH" 2>&1 | grep -q '^Authority=Developer ID Application:'
fi
if [[ $mode == --notarize ]]; then
    ditto -c -k --keepParent "$APP_PATH" "$out/Submission.zip"
    xcrun notarytool submit "$out/Submission.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP_PATH"
    xcrun stapler validate "$APP_PATH"
    spctl --assess --type execute --verbose "$APP_PATH"
fi
ditto -c -k --keepParent "$APP_PATH" "$out/DropForge.zip"
echo "$out/DropForge.zip"
