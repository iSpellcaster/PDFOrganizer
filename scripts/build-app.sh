#!/bin/bash
# Builds "PDF Organizer.app" into ./build so you can drag it into /Applications.
#
#   ./scripts/build-app.sh               build and sign
#   ./scripts/build-app.sh --notarize    build, sign, notarize and staple (for giving the app to others)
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
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"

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

rm -rf "$APP" "$ZIP"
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
    <key>CFBundleShortVersionString</key><string>0.2</string>
    <key>CFBundleVersion</key><string>2</string>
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
    echo "Uploading to Apple for notarization (usually takes a few minutes)…"
    ditto -c -k --keepParent "$APP" "$ZIP"
    RESULT="$(xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 || true)"
    echo "$RESULT"
    if ! grep -q "status: Accepted" <<<"$RESULT"; then
        SUBMISSION_ID="$(sed -n 's/^ *id: *//p' <<<"$RESULT" | head -n 1)"
        echo "Notarization did not succeed." >&2
        if [[ -n "$SUBMISSION_ID" ]]; then
            echo "Details:  xcrun notarytool log $SUBMISSION_ID --keychain-profile $NOTARY_PROFILE" >&2
        fi
        exit 1
    fi
    xcrun stapler staple "$APP"
    # Re-create the zip so it contains the stapled app.
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "Gatekeeper check:"
    spctl --assess --type execute --verbose=2 "$APP"
    echo "Ready to share: $ZIP"
fi

touch "$APP"   # make Finder/Dock pick up icon changes
echo "Built: $APP"
