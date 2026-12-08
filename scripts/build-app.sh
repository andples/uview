#!/bin/bash
# Builds build/uview.app. With --install, copies it to /Applications (or ~/Applications)
# and links the `uview` command into ~/.local/bin.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=${CONFIG:-release}
VERSION=$(sed -n 's/^let version = "\(.*\)"/\1/p' Sources/uview/main.swift)
swift build -c "$CONFIG" --product uview
BIN=$(swift build -c "$CONFIG" --show-bin-path)

APP=build/uview.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/uview" "$APP/Contents/MacOS/uview"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

TYPES=""
for t in public.image public.png public.jpeg com.compuserve.gif org.webmproject.webp public.heic \
         public.heif public.tiff com.microsoft.bmp public.svg-image com.microsoft.ico public.avif \
         public.jpeg-2000 public.camera-raw-image com.adobe.photoshop-image; do
  TYPES+="<string>$t</string>"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.andples.uview</string>
  <key>CFBundleName</key><string>uview</string>
  <key>CFBundleDisplayName</key><string>uview</string>
  <key>CFBundleExecutable</key><string>uview</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array>$TYPES</array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>None</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  DEST=/Applications
  [[ -w "$DEST" ]] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  osascript -e 'tell application id "com.andples.uview" to quit' >/dev/null 2>&1 || true
  rm -rf "$DEST/uview.app"
  cp -R "$APP" "$DEST/"
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
  "$LSREGISTER" -f "$DEST/uview.app"
  mkdir -p "$HOME/.local/bin"
  ln -sf "$DEST/uview.app/Contents/MacOS/uview" "$HOME/.local/bin/uview"
  echo "Installed $DEST/uview.app and ~/.local/bin/uview"
fi
