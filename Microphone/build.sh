#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
SRC="$BUILD/BlackHole"
XCODE_OUT="$BUILD/xcode"
DRIVER="$BUILD/SideLensMic.driver"
PKG="$BUILD/SideLensMic.pkg"
PKG_ROOT="$BUILD/pkgroot"
SOURCE_TGZ="$BUILD/BlackHole-v0.7.1-e2b22aa.tar.gz"

BLACKHOLE_REPO="https://github.com/ExistentialAudio/BlackHole.git"
BLACKHOLE_TAG="v0.7.1"
BLACKHOLE_COMMIT="e2b22aaaba4e507a097131704bf96dabc004d9cf"
STOCK_FACTORY_UUID="e395c745-4eea-4d94-bb92-46224221047c"
FACTORY_UUID="E61DCE3A-B939-4D64-AFC3-7FFD266FF0B0"
BUNDLE_ID="local.sidelens.mic"
DRIVER_NAME="SideLensMic"
PACKAGE_VERSION="0.7.1"

mkdir -p "$BUILD"

if [[ ! -d "$SRC/.git" ]]; then
  git clone --depth 1 --branch "$BLACKHOLE_TAG" "$BLACKHOLE_REPO" "$SRC"
fi

CURRENT_COMMIT="$(git -C "$SRC" rev-parse HEAD)"
if [[ "$CURRENT_COMMIT" != "$BLACKHOLE_COMMIT" ]]; then
  echo "BlackHole checkout is $CURRENT_COMMIT, expected $BLACKHOLE_COMMIT" >&2
  exit 1
fi

git -C "$SRC" archive --format=tar.gz --prefix="BlackHole-${BLACKHOLE_TAG}/" -o "$SOURCE_TGZ" HEAD

rm -rf "$XCODE_OUT" "$DRIVER" "$PKG_ROOT" "$PKG" "$BUILD/host_test" "$BUILD/pkgexpand"

xcodebuild \
  -project "$SRC/BlackHole.xcodeproj" \
  -configuration Release \
  -target BlackHole \
  -xcconfig "$ROOT/SideLensMic.xcconfig" \
  CONFIGURATION_BUILD_DIR="$XCODE_OUT" \
  GCC_PREFIX_HEADER="$ROOT/SideLensMic_Prefix.h" \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_REQUIRED=NO

BUILT_DRIVER="$XCODE_OUT/${DRIVER_NAME}.driver"
if [[ ! -d "$BUILT_DRIVER" ]]; then
  echo "xcodebuild did not produce $BUILT_DRIVER" >&2
  exit 1
fi

python3 - "$BUILT_DRIVER/Contents/Info.plist" "$STOCK_FACTORY_UUID" "$FACTORY_UUID" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
text = path.read_text()
stock, unique = sys.argv[2], sys.argv[3]
if stock not in text:
    raise SystemExit("stock factory UUID not found in Info.plist")
path.write_text(text.replace(stock, unique))
PY

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$BUILT_DRIVER/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName SideLens Mic" "$BUILT_DRIVER/Contents/Info.plist" || true

# Drop upstream branding and installer docs from the modified bundle.
rm -f \
  "$BUILT_DRIVER/Contents/Resources/BlackHole.icns" \
  "$BUILT_DRIVER/Contents/Resources/README.md" \
  "$BUILT_DRIVER/Contents/Resources/CHANGELOG.md"
if [[ -f "$BUILT_DRIVER/Contents/Resources/BlackHole.icns" ]]; then
  echo "failed to remove BlackHole.icns" >&2
  exit 1
fi

# Keep the GPL license with the binary.
if [[ ! -f "$BUILT_DRIVER/Contents/Resources/LICENSE" ]]; then
  mkdir -p "$BUILT_DRIVER/Contents/Resources"
  cp "$SRC/LICENSE" "$BUILT_DRIVER/Contents/Resources/LICENSE"
fi

codesign --force --deep --sign - "$BUILT_DRIVER"
codesign --verify --verbose=2 "$BUILT_DRIVER"

cp -R "$BUILT_DRIVER" "$DRIVER"

mkdir -p "$PKG_ROOT"
cp -R "$DRIVER" "$PKG_ROOT/SideLensMic.driver"

pkgbuild \
  --root "$PKG_ROOT" \
  --identifier "$BUNDLE_ID" \
  --version "$PACKAGE_VERSION" \
  --install-location /Library/Audio/Plug-Ins/HAL \
  "$PKG"

clang -o "$BUILD/host_test" "$ROOT/host_test.c" -framework CoreFoundation -framework CoreAudio
"$BUILD/host_test" "$DRIVER"

echo
echo "Inspecting package payload"
pkgutil --payload-files "$PKG"
pkgutil --expand "$PKG" "$BUILD/pkgexpand"
echo
echo "Package info"
pkgutil --pkg-info-plist "$PKG" 2>/dev/null || true
ls -la "$BUILD/pkgexpand"
if [[ -d "$BUILD/pkgexpand/Scripts" ]]; then
  echo "unexpected Scripts directory in package" >&2
  exit 1
fi

echo
echo "Built $DRIVER"
echo "Built $PKG"
echo "Device name: SideLens Mic 2ch"
echo "Device UID: SideLensMic2ch_UID"
echo "Bundle ID: $BUNDLE_ID"
echo "Factory UUID: $FACTORY_UUID"
