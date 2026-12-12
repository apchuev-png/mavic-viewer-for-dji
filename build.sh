#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="${MAVIC_APP_OUTPUT:-/private/tmp/aero-viewer-build/Mavic Viewer for DJI.app}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -target arm64-apple-macos14.0 -swift-version 5 -parse-as-library -O -module-cache-path /private/tmp/mavic-swift-cache "$ROOT/Sources/MavicViewer.swift" "$ROOT/Sources/Localization.swift" "$ROOT/Sources/NetworkVideo.swift" -o "$APP/Contents/MacOS/MavicViewer" -framework SwiftUI -framework AVFoundation -framework AppKit -framework WebKit
mkdir -p "$APP/Contents/Resources/Video"
cp "$ROOT/Video/server.mjs" "$ROOT/Video/watch.html" "$ROOT/Video/hls.min.js" "$ROOT/Video/hls.LICENSE" "$ROOT/Video/mediamtx.LICENSE" "$APP/Contents/Resources/Video/"
if [ -f "$APP/Contents/Resources/Video/mediamtx" ]; then chmod u+w "$APP/Contents/Resources/Video/mediamtx"; fi
cp /opt/homebrew/bin/mediamtx "$APP/Contents/Resources/Video/mediamtx"
codesign --force --sign - "$APP/Contents/Resources/Video/mediamtx"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MavicViewer</string>
<key>CFBundleIdentifier</key><string>local.apchuev.mavicviewer</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleName</key><string>Mavic Viewer for DJI</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4.0</string>
<key>CFBundleVersion</key><string>7</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSCameraUsageDescription</key><string>Просмотр и запись видео с подключенного HDMI-видеозахвата.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
xattr -d com.apple.FinderInfo "$APP" 2>/dev/null || true
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "$APP"
