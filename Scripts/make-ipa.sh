#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build/ipa"
rm -rf "$BUILD"
xcodebuild -project "$ROOT/PancakeRestore.xcodeproj" -scheme PancakeRestore -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$BUILD/derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
APP="$(find "$BUILD/derived/Build/Products/Release-iphoneos" -maxdepth 1 -name 'PancakeRestore.app' -print -quit)"
[ -n "$APP" ] || { echo "error: PancakeRestore.app was not built" >&2; exit 1; }
mkdir -p "$BUILD/Payload"
cp -R "$APP" "$BUILD/Payload/"
(cd "$BUILD" && zip -qry "$ROOT/PancakeRestore.ipa" Payload)
echo "Wrote $ROOT/PancakeRestore.ipa"
