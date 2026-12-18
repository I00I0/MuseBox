#!/usr/bin/env bash
# macOS 本地出包：MuseBox 未签名 IPA
# 用法: ./scripts/build_ipa.sh [bundle_id]
set -euo pipefail

cd "$(dirname "$0")/.."
BID="${1:-com.eni.musebox}"

command -v xcodegen >/dev/null 2>&1 || { echo "缺少 xcodegen: brew install xcodegen"; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "缺少 Xcode 命令行工具"; exit 1; }
command -v ldid >/dev/null 2>&1 || { echo "缺少 ldid: 见 README"; exit 1; }

xcodegen generate

xcodebuild \
  -project MuseBox.xcodeproj \
  -scheme MuseBox \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  PRODUCT_BUNDLE_IDENTIFIER="$BID" \
  build

APP="build/Build/Products/Release-iphoneos/MuseBox.app"
[ -d "$APP" ] || { echo "构建产物不存在: $APP"; exit 1; }

rm -rf out
mkdir -p out/Payload
cp -R "$APP" out/Payload/
ldid -Sentitlements/TrollStore.entitlements "out/Payload/MuseBox.app/MuseBox"

(cd out && zip -qry MuseBox.ipa Payload)
echo "OK -> $(pwd)/out/MuseBox.ipa"
