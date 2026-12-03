#!/bin/bash
# Builds "PDF Organizer.app" into ./build so you can drag it into /Applications.
#
#   ./scripts/build-app.sh               build and sign
#   ./scripts/build-app.sh --notarize    build, sign, notarize and staple, then create
#                                        build/PDF Organizer.dmg (notarized too) and a clean zip
#                                        for giving the app to others
#
# Signing: uses the first "Developer ID Application" certificate in your keychain.
#   Without one, the app is signed ad hoc (fine on your own Mac).
#   Override with:  SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./scripts/build-app.sh
#
# Notarization needs a one-time credential profile in the keychain (see README):
#   xcrun notarytool store-credentials "notary" --apple-id you@example.com --team-id TEAMID
#   Use a different profile name with:  NOTARY_PROFILE=name ./scripts/build-app.sh --notarize
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARIZE=false
for arg in "$@"; do
    case "$arg" in
        --notarize) NOTARIZE=true ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

APP="build/PDF Organizer.app"
ZIP="build/PDF Organizer.zip"
DMG="build/PDF Organizer.dmg"
DMG_STAGE="build/dmg-contents"
UPLOAD_ZIP="build/notarize-upload.zip"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"

# Uploads a file to Apple's notary service and waits; stops the script if it isn't accepted.
notarize() {
    local file="$1" result submission_id
    echo "Uploading $(basename "$file") to Apple for notarization (usually takes a few minutes)…"
    result="$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 || true)"
    echo "$result"
    if ! grep -q "status: Accepted" <<<"$result"; then
        submission_id="$(sed -n 's/^ *id: *//p' <<<"$result" | head -n 1)"
        echo "Notarization of $(basename "$file") did not succeed." >&2
        if [[ -n "$submission_id" ]]; then
            echo "Details:  xcrun notarytool log $submission_id --keychain-profile $NOTARY_PROFILE" >&2
        fi
        exit 1
    fi
}

# --- Pick the signing identity ---------------------------------------------
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
    if $NOTARIZE; then
        echo "Notarization needs a 'Developer ID Application' certificate, but none was found." >&2
        exit 1
    fi
    SIGN_IDENTITY="-"
fi

# --- Build -----------------------------------------------------------------
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP" "$ZIP" "$DMG" "$DMG_STAGE" "$UPLOAD_ZIP"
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

# --- Sign ------------------------------------------------------------------
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "Signing ad hoc (no Developer ID certificate found)…"
    codesign --force --sign - "$APP"
else
    echo "Signing with: $SIGN_IDENTITY"
    # Hardened runtime + secure timestamp are required for notarization.
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

# --- Notarize --------------------------------------------------------------
if $NOTARIZE; then
    # 1. Notarize the app itself and staple the ticket to it,
    #    so the app also passes Gatekeeper offline after it was copied out of the disk image.
    ditto -c -k --keepParent "$APP" "$UPLOAD_ZIP"
    notarize "$UPLOAD_ZIP"
    rm -f "$UPLOAD_ZIP"
    xcrun stapler staple "$APP"
    echo "Gatekeeper check (app):"
    spctl --assess --type execute --verbose=2 "$APP"

    # 2. Disk image: the stapled app plus an "Applications" shortcut for drag-to-install.
    mkdir -p "$DMG_STAGE"
    ditto "$APP" "$DMG_STAGE/PDF Organizer.app"
    ln -s /Applications "$DMG_STAGE/Applications"
    hdiutil create -volname "PDF Organizer" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG"
    rm -rf "$DMG_STAGE"
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
    notarize "$DMG"
    xcrun stapler staple "$DMG"
    echo "Gatekeeper check (disk image):"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"

    # 3. Zip without macOS metadata ("._" entries), so any unzip tool extracts it correctly.
    ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$APP" "$ZIP"

    echo
    echo "Ready to share:"
    echo "  $DMG   (recommended)"
    echo "  $ZIP"
fi

touch "$APP"   # make Finder/Dock pick up icon changes
echo "Built: $APP"
