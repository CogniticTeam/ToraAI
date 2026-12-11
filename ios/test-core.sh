#!/bin/bash
set -euo pipefail

project="$(dirname "${BASH_SOURCE[0]}")"
developer="$(/usr/bin/xcode-select -p)"
compiler="$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
platform="$developer/Platforms/MacOSX.platform"
sdk="$platform/Developer/SDKs/MacOSX.sdk"
workspace="$(mktemp -d "${TMPDIR%/}/tora-chat-tests.XXXXXX")"
bundle="$workspace/CoveyChatCoreTests.xctest"
mkdir -p "$bundle/Contents/MacOS" "$workspace/clang-cache" "$workspace/swift-cache"
export CLANG_MODULE_CACHE_PATH="$workspace/clang-cache"
export SWIFT_MODULECACHE_PATH="$workspace/swift-cache"

"$compiler" \
  -sdk "$sdk" -target "$(uname -m)-apple-macosx14.0" \
  -swift-version 5 -enable-testing -parse-as-library \
  -emit-library -emit-module -module-name CoveyChatCore \
  -module-cache-path "$workspace/swift-cache" \
  -emit-module-path "$workspace/CoveyChatCore.swiftmodule" \
  -o "$workspace/libCoveyChatCore.dylib" \
  "$project/Covey/ChatTypes.swift" "$project/Covey/AppModel.swift" \
  "$project/Covey/Services/"*.swift "$project/Shared/SharedInbox.swift" -lsqlite3

plutil -create xml1 "$bundle/Contents/Info.plist"
plutil -insert CFBundleExecutable -string CoveyChatCoreTests "$bundle/Contents/Info.plist"
plutil -insert CFBundlePackageType -string BNDL "$bundle/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.cogniticteam.tora.core-tests "$bundle/Contents/Info.plist"

"$compiler" \
  -sdk "$sdk" -target "$(uname -m)-apple-macosx14.0" \
  -swift-version 5 -parse-as-library -module-name CoveyChatCoreTests \
  -module-cache-path "$workspace/swift-cache" \
  -I "$workspace" -L "$workspace" -lCoveyChatCore \
  -I "$platform/Developer/usr/lib" -L "$platform/Developer/usr/lib" \
  -F "$platform/Developer/Library/Frameworks" -framework XCTest \
  -Xlinker -bundle \
  -Xlinker -rpath -Xlinker "$workspace" \
  -Xlinker -rpath -Xlinker "$platform/Developer/Library/Frameworks" \
  -Xlinker -rpath -Xlinker "$platform/Developer/usr/lib" \
  "$project/Tests/"*.swift -o "$bundle/Contents/MacOS/CoveyChatCoreTests"

"$developer/usr/bin/xctest" "$bundle"
