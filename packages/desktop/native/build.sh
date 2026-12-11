#!/bin/sh
# Builds native/build/covey_passkeys.node (universal arm64 + x86_64). Node-API is ABI-stable, so
# Node's own headers are enough; no Electron headers or node-gyp download needed.
set -eu
cd "$(dirname "$0")"
NODE_INCLUDE="${NODE_INCLUDE:-$(dirname "$(dirname "$(command -v node)")")/include/node}"
mkdir -p build
clang++ -std=c++17 -fobjc-arc -fvisibility=hidden -O2 -Wall \
  -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 \
  -I"$NODE_INCLUDE" -DNAPI_VERSION=8 \
  -bundle -undefined dynamic_lookup \
  -framework AppKit -framework AuthenticationServices \
  -o build/covey_passkeys.node passkeys.mm
echo "built native/build/covey_passkeys.node"
