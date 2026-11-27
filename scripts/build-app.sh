#!/bin/bash
# Builds "PDF Organizer.app" into ./build so you can drag it into /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP="build/PDF Organizer.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PDFOrganizer" "$APP/Contents/MacOS/PDFOrganizer"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>PDF Organizer</string>
    <key>CFBundleDisplayName</key><string>PDF Organizer</string>
    <key>CFBundleIdentifier</key><string>local.pdforganizer</string>
    <key>CFBundleExecutable</key><string>PDFOrganizer</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSDocumentsFolderUsageDescription</key><string>PDF Organizer scans the folders you add to a library.</string>
    <key>NSDesktopFolderUsageDescription</key><string>PDF Organizer scans the folders you add to a library.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>PDF Organizer scans the folders you add to a library.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
touch "$APP"   # make Finder/Dock pick up icon changes
echo "Built: $APP"
