#!/bin/bash
# build-dmg.sh - Builds WideAwake app bundle and DMG
# Run from the project root: ./scripts/build-dmg.sh

set -e

echo "=== Building WideAwake DMG ==="

# Resolve project root (directory containing this script's parent)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# 1. Build the release binary
echo "▶ Building app binary..."
cd "$PROJECT_ROOT"
swift build -c release

# 2. Create app bundle structure
BUNDLE_ROOT="$PROJECT_ROOT/.build/WideAwake-appbundle"
APP_PATH="$BUNDLE_ROOT/WideAwake.app"

rm -rf "$BUNDLE_ROOT"
mkdir -p "$APP_PATH/Contents/MacOS"
mkdir -p "$APP_PATH/Contents/Resources"

# Copy binary
cp "$PROJECT_ROOT/.build/release/WideAwake" "$APP_PATH/Contents/MacOS/WideAwake"
chmod 755 "$APP_PATH/Contents/MacOS/WideAwake"

# Copy helper resources into the app bundle
cp "$PROJECT_ROOT/helper/helper.sh" "$APP_PATH/Contents/Resources/helper.sh"
chmod 755 "$APP_PATH/Contents/Resources/helper.sh"
cp "$PROJECT_ROOT/helper/com.user.wideawake.helper.plist" "$APP_PATH/Contents/Resources/com.user.wideawake.helper.plist"

# Copy the app icon (generated from assets/ via scripts/make-icon.swift)
cp "$PROJECT_ROOT/assets/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"

# Info.plist
cat > "$APP_PATH/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>WideAwake</string>
    <key>CFBundleExecutable</key><string>WideAwake</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.user.wideawake</string>
    <key>CFBundleName</key><string>WideAwake</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.3.1</string>
    <key>CFBundleVersion</key><string>6</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

# 3. Sign the app.
#    Default is an ad-hoc signature, which is fine for local use but makes macOS
#    label the app "Unidentified Developer" and show the Gatekeeper warning on
#    other Macs. Set SIGN_IDENTITY to a "Developer ID Application: Name (TEAMID)"
#    certificate (Apple Developer Program) to get a real developer name, and set
#    NOTARY_PROFILE (a notarytool keychain profile) to also notarize + staple.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

echo "▶ Signing app bundle (identity: $SIGN_IDENTITY)..."
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --deep -s - "$APP_PATH"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_PATH"
fi

if [ -n "$NOTARY_PROFILE" ]; then
    echo "▶ Notarizing app..."
    NOTARY_ZIP="$PROJECT_ROOT/.build/WideAwake-notarize.zip"
    rm -f "$NOTARY_ZIP"
    ditto -c -k --keepParent "$APP_PATH" "$NOTARY_ZIP"
    xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP_PATH"
    rm -f "$NOTARY_ZIP"
fi

# 4. Create DMG staging folder
DMG_STAGING="$PROJECT_ROOT/.build/dmg-staging"
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"

# Copy app bundle into staging
cp -R "$APP_PATH" "$DMG_STAGING/"

# Add Applications symlink for drag-to-install
ln -sfn /Applications "$DMG_STAGING/Applications"

# 5. Build the DMG
echo "▶ Building DMG..."
DMG_DIR="$PROJECT_ROOT/dist"
DMG_PATH="$DMG_DIR/WideAwake.dmg"
mkdir -p "$DMG_DIR"
rm -f "$DMG_PATH"
hdiutil create -volname "WideAwake" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"

if [ -n "$NOTARY_PROFILE" ]; then
    echo "▶ Notarizing and stapling DMG..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
fi

echo "✅ Done! DMG created at: $DMG_PATH"
