#!/bin/bash
set -euo pipefail

ios_dir="$(cd "$(dirname "$0")" && pwd)"
destination="$ios_dir/.qq-sdk"
url='https://tangram-1251316161.file.myqcloud.com/files/20261124/b2f08ee4ea0956ad5a41317634d71bad.zip'
checksum='0c5747510627ce7f44b0a33bff20aa41c35a28d54c7a305bb9a764d8d7e56e54'
if [ -f "$destination/archive.sha256" ] &&
   [ "$(cat "$destination/archive.sha256")" = "$checksum" ] &&
   [ -f "$destination/TencentOpenAPI.xcframework/ios-arm64/TencentOpenAPI.framework/TencentOpenAPI" ] &&
   [ -f "$destination/TencentOpenAPI.xcframework/ios-arm64_x86_64-simulator/TencentOpenAPI.framework/TencentOpenAPI" ] &&
   [ -f "$destination/TencentOpenAPIPrivacy.bundle/PrivacyInfo.xcprivacy" ] &&
   /usr/bin/codesign --verify --strict "$destination/TencentOpenAPI.xcframework" 2>/dev/null; then
    exit 0
fi

work="$(mktemp -d "$ios_dir/.qq-sdk.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
if [ "$#" -gt 0 ]; then
    cp "$1" "$work/distribution.zip"
else
    curl --fail --location --silent --show-error --proto '=https' --max-time 60 \
        --output "$work/distribution.zip" "$url"
fi
printf '%s  %s\n' "$checksum" "$work/distribution.zip" | shasum -a 256 -c -

unzip -p "$work/distribution.zip" TencentOpenAPI_xcframework_Lite.zip > "$work/lite.zip"
payload="$work/installed"
framework="$payload/TencentOpenAPI.xcframework"
mkdir -p "$framework"
/usr/bin/ditto -x -k "$work/lite.zip" "$framework"

# Include Tencent's privacy manifest as a resource because the SDK is linked statically.
privacy="$payload/TencentOpenAPIPrivacy.bundle"
mkdir -p "$privacy"
cp "$framework/ios-arm64/TencentOpenAPI.framework/PrivacyInfo.xcprivacy" "$privacy/"
cat > "$privacy/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.cogniticteam.tora.qqsdk.privacy</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
</dict>
</plist>
PLIST
printf '%s\n' "$checksum" > "$payload/archive.sha256"
chmod -R go-w "$payload"
/usr/bin/codesign --verify --strict "$framework"
if [ -e "$destination" ]; then
    mv "$destination" "$work/previous"
fi
if ! mv "$payload" "$destination"; then
    if [ -e "$work/previous" ]; then mv "$work/previous" "$destination"; fi
    exit 1
fi
