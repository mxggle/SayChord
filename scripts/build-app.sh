#!/bin/bash
# Builds dist/SayChord.app (Release, Apple Silicon only) and signs it.
# usage: [SIGN_IDENTITY="certificate name"] [OUT=folder] scripts/build-app.sh
# The finished app replaces the old one only after its signature has been checked. Quit the app first.
set -euo pipefail
cd "$(dirname "$0")/.."

# The default build system compiles MLX's shaders itself and needs Xcode's Metal toolchain.
# The native one does not; the finished shader library is in Resources.
swift build -c release --build-system native --product Lite

NAME="SayChord.app"
APP=".build/app/$NAME"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Lite "$APP/Contents/MacOS/SayChord"
strip -x "$APP/Contents/MacOS/SayChord"
cp -X Resources/Info.plist "$APP/Contents/Info.plist"
cp -X Resources/AppIcon.icns Resources/StatusTemplate*.png Resources/SayChordBusy.svg "$APP/Contents/Resources/"
cp -RX Resources/mlx-swift_Cmlx.bundle "$APP/Contents/Resources/"
# Localized resources of the Hugging Face tokenizer packages, looked up at run time.
for bundle in .build/release/*.bundle; do
  case "$bundle" in *mlx-swift_Cmlx*|*Tests*) ;; *) cp -RX "$bundle" "$APP/Contents/Resources/" ;; esac
done
cp -X LICENSE "$APP/Contents/Resources/"
# Keep the notices of the pinned dependencies alongside the application license.
NOTICES="$APP/Contents/Resources/ThirdPartyNotices"
mkdir -p "$NOTICES"
for project in .build/checkouts/*; do
  for notice in "$project"/LICENSE* "$project"/NOTICE*; do
    if [[ -f "$notice" ]]; then
      cp -X "$notice" "$NOTICES/$(basename "$project")-$(basename "$notice")"
    fi
  done
done


# Part of macOS 26 only. Older systems need the copy in the app; Apple's signature on it stays valid.
SPAN="$(dirname "$(xcrun --find swift)")/../lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib"
mkdir -p "$APP/Contents/Frameworks"
xcrun lipo "$SPAN" -thin arm64 -output "$APP/Contents/Frameworks/libswiftCompatibilitySpan.dylib"
BIN="$APP/Contents/MacOS/SayChord"
otool -l "$BIN" | awk '/LC_RPATH/{r=1} r&&/ path /{print $2; r=0}' | grep Xcode | while read -r path; do install_name_tool -delete_rpath "$path" "$BIN" 2>/dev/null; done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$BIN" 2>/dev/null

# Development builds default to ad hoc signing. For updates, keep a stable signing identity.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
codesign --force --options runtime --entitlements Resources/Lite.entitlements --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"

OUT="${OUT:-dist}"
mkdir -p "$OUT"
rm -rf "$OUT/$NAME"
mv "$APP" "$OUT/$NAME"
echo "Verified $NAME"
du -sh "$OUT/$NAME"
