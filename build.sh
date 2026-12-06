#!/bin/zsh
# Build + (optionally) install the SuperCast U6T OBS source plugin.
#   ./build.sh            → build/supercast-u6t.plugin + dist/supercast-u6t-<ver>-macos-arm64.zip
#   ./build.sh install    → also copy to ~/Library/Application Support/obs-studio/plugins/
# Requires: Command Line Tools, Homebrew libusb + simde, /Applications/OBS.app (33.x, arm64).
set -euo pipefail
ROOT="${0:A:h}"
cd "$ROOT"
SRC="$ROOT/core"
VERSION="$(cat "$ROOT/VERSION")"   # e.g. 0.1.0-alpha
OBS_FW="/Applications/OBS.app/Contents/Frameworks"
LIBUSB="$(brew --prefix libusb 2>/dev/null || echo /opt/homebrew/opt/libusb)/lib/libusb-1.0.0.dylib"
TARGET="arm64-apple-macos14.0"
NAME="supercast-u6t"
BUILD="$ROOT/build"
BUNDLE="$BUILD/$NAME.plugin"

rm -rf "$BUILD"; mkdir -p "$BUILD/obj" "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Frameworks" "$BUNDLE/Contents/Resources"
cp third_party/libusb/COPYING "$BUNDLE/Contents/Resources/libusb-COPYING.txt"

echo "• C glue"
clang -c -O2 -fPIC -target "$TARGET" -Wall -Wno-unused-parameter \
  -I third_party/libobs -I /opt/homebrew/include \
  src/plugin-main.c -o "$BUILD/obj/plugin-main.o"

echo "• Swift capture engine + OBS bridge"
# Shared with the viewer app (no UI / AppKit-only files).
SWIFT_SRCS=(
  "$SRC/DebugLog.swift" "$SRC/SyncPrimitives.swift" "$SRC/CaptureEngine.swift"
  "$SRC"/USB/*.swift "$SRC"/Video/*.swift
  src/SuperCastOBS.swift
)
swiftc -O -wmo -target "$TARGET" -module-name SuperCastOBS -parse-as-library \
  -import-objc-header src/sc_bridge.h \
  -I "$ROOT/core/CLibUSB" -I /opt/homebrew/include \
  -emit-library -o "$BUNDLE/Contents/MacOS/$NAME" \
  "${SWIFT_SRCS[@]}" "$BUILD/obj/plugin-main.o" \
  -F "$OBS_FW" -framework libobs \
  -L /opt/homebrew/lib -lusb-1.0 \
  -Xlinker -rpath -Xlinker @loader_path/../Frameworks \
  -Xlinker -install_name -Xlinker "@rpath/$NAME"

echo "• bundle libusb"
cp "$LIBUSB" "$BUNDLE/Contents/Frameworks/libusb-1.0.0.dylib"
chmod u+w "$BUNDLE/Contents/Frameworks/libusb-1.0.0.dylib"
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$BUNDLE/Contents/Frameworks/libusb-1.0.0.dylib"
OLD=$(otool -L "$BUNDLE/Contents/MacOS/$NAME" | awk '/libusb/ {print $1}')
install_name_tool -change "$OLD" "@rpath/libusb-1.0.0.dylib" "$BUNDLE/Contents/MacOS/$NAME"

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>io.github.supercast-u6t.obs-plugin</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION%%-*}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST

# Drop build-machine toolchain rpaths.
for rp in $(otool -l "$BUNDLE/Contents/MacOS/$NAME" | awk '/LC_RPATH/{getline;getline;print $2}' | grep -E "^/Library|^/opt"); do
  install_name_tool -delete_rpath "$rp" "$BUNDLE/Contents/MacOS/$NAME"
done
if otool -L "$BUNDLE/Contents/MacOS/$NAME" | grep -q /opt/homebrew; then echo "✗ still references Homebrew"; exit 1; fi

echo "• sign (ad-hoc)"
codesign --force --sign - "$BUNDLE/Contents/Frameworks/libusb-1.0.0.dylib"
codesign --force --sign - "$BUNDLE"

otool -L "$BUNDLE/Contents/MacOS/$NAME" | sed 's/^/    /'
mkdir -p "$ROOT/dist"
ZIP="$ROOT/dist/$NAME-$VERSION-macos-arm64.zip"
rm -f "$ZIP"; ditto -c -k --norsrc --noextattr --noacl --keepParent "$BUNDLE" "$ZIP"
echo "✓ $BUNDLE"
echo "✓ $ZIP"

if [[ "${1:-}" == "install" ]]; then
  DEST="$HOME/Library/Application Support/obs-studio/plugins"
  mkdir -p "$DEST"
  rm -rf "$DEST/$NAME.plugin"
  cp -R "$BUNDLE" "$DEST/"
  echo "✓ installed → $DEST/$NAME.plugin (restart OBS)"
fi
