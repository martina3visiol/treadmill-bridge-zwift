#!/bin/bash
# Builds "Treadmill Bridge.app" and a DMG. Needs only the Command Line Tools (the UI avoids @State, whose macro plugin ships with Xcode). The app is ad-hoc signed, not notarized.
set -euo pipefail
cd "$(dirname "$0")"
NAME="Treadmill Bridge"
# The bundle identifier is what macOS keys preferences and the Bluetooth permission on. A private override
# (for an existing install) goes in .build.local, which is not committed: BUNDLE_ID="your.identifier"
BUNDLE_ID="app.treadmillbridge"
[ -f .build.local ] && . ./.build.local
OUT=".build/app"
APP="$OUT/$NAME.app"
rm -rf "$OUT" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp Sounds/*.wav Fonts/* Icon/AppIcon.icns "$APP/Contents/Resources/"
swiftc -swift-version 5 -O -parse-as-library Workout.swift Fit.swift WorkoutText.swift App/*.swift -o "$APP/Contents/MacOS/TreadmillBridge"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleDisplayName</key><string>$NAME</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>TreadmillBridge</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>Treadmill Bridge connects to your treadmill to read it and run workouts, and shows it to Zwift.</string>
</dict></plist>
PLIST

# A stable local certificate keeps the app's identity across builds, so the Keychain stops re-asking.
# Without it the app is signed ad hoc and macOS asks again after every build.
IDENTITY="Treadmill Bridge Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --deep --sign "$IDENTITY" "$APP"
else
  codesign --force --deep --sign - "$APP"
fi

STAGE="$OUT/dmg"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Treadmill-Bridge.dmg" >/dev/null
echo "Built: $APP"
echo "Built: $OUT/Treadmill-Bridge.dmg"
