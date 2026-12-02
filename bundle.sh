#!/usr/bin/env bash

# Build JPEGmicro.app: the SwiftUI app (mac/) with the Rust engine (jpegmicro-cli) beside it.
# Pass --install to copy it into /Applications/Werkzeuge (set APPS_DIR to change).

set -euo pipefail
cd "$(dirname "$0")"

cargo build --release
swift build -c release --package-path mac

# Assembled in a .noindex folder, so Spotlight and Alfred don't list a second copy.
APP="target/bundle.noindex/JPEGmicro.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --package-path mac --show-bin-path)/JPEGmicro" "$APP/Contents/MacOS/JPEGmicro"
cp target/release/jpegmicro-cli "$APP/Contents/MacOS/jpegmicro-cli"
cp LICENSE THIRD_PARTY_LICENSES "$APP/Contents/Resources/"

# Icon: 1024 px PNG -> .icns
ICONSET="target/JPEGmicro.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size assets/icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) assets/icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/JPEGmicro.icns"
rm -rf "$ICONSET"

VERSION=$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>JPEGmicro</string>
  <key>CFBundleDisplayName</key><string>JPEGmicro</string>
  <key>CFBundleIdentifier</key><string>local.jpegmicro</string>
  <key>CFBundleExecutable</key><string>JPEGmicro</string>
  <key>CFBundleIconFile</key><string>JPEGmicro</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature. The app is not notarized, so Gatekeeper blocks the first
# launch of a downloaded copy until the user allows it.
codesign --force --deep --sign - "$APP"

echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  # A normal quit lets a file mid-swap land first.
  if pgrep -xq JPEGmicro; then
    osascript -e 'quit app "JPEGmicro"'
    for _ in {1..100}; do pgrep -xq JPEGmicro || break; sleep 0.2; done
  fi
  APPS_DIR="${APPS_DIR:-/Applications/Werkzeuge}"
  mkdir -p "$APPS_DIR"
  rm -rf "$APPS_DIR/JPEGmicro.app"
  cp -R "$APP" "$APPS_DIR/"
  echo "Installed to $APPS_DIR/JPEGmicro.app"
fi
