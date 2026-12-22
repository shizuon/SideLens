#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build dist
stage=$(mktemp -d "$PWD/build/pack.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
case "$1" in
  mac)
    xcodebuild -project SideLens.xcodeproj -scheme SideLens -configuration Release \
      -destination 'generic/platform=macOS' -derivedDataPath build/ReleaseMac \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="${SIGN_IDENTITY:--}" \
      ONLY_ACTIVE_ARCH=NO build
    app=build/ReleaseMac/Build/Products/Release/SideLens.app
    codesign --verify --strict --deep "$app"
    ditto "$app" "$stage/SideLens.app"
    ditto -c -k --sequesterRsrc --keepParent "$stage/SideLens.app" dist/SideLens-Mac.zip
    if [[ -d dist/SideLens.app ]]; then mv dist/SideLens.app "$stage/previous.app"; fi
    mv "$stage/SideLens.app" dist/
    ;;
  phone)
    xcodebuild -project SideLens.xcodeproj -scheme SideLensMobile -configuration Release \
      -destination 'generic/platform=iOS' -derivedDataPath build/ReleasePhone \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
    mkdir "$stage/Payload"
    ditto build/ReleasePhone/Build/Products/Release-iphoneos/SideLensMobile.app "$stage/Payload/SideLensMobile.app"
    ditto -c -k --norsrc --keepParent "$stage/Payload" dist/SideLens-iPhone-unsigned.ipa
    unzip -tq dist/SideLens-iPhone-unsigned.ipa
    ;;
  *)
    echo "Usage: Tools/Package.sh mac|phone" >&2
    exit 2
    ;;
esac
