#!/bin/sh
# Wraps the SwiftPM build of the VoCat app in a VoCat.app bundle, so the system
# finds its localizations (SwiftUI reads strings from the main bundle).
#
#   macos/scripts/build-app.sh [debug|release]   → macos/VoCat/.build/VoCat.app
#
# Development builds only: ad-hoc signed and without the daemon binaries.
# Signed, notarized packaging is milestone M5.
set -eu
config=${1:-debug}
cd "$(dirname "$0")/../VoCat"
swift build -c "$config" --product VoCat
bin=$(swift build -c "$config" --show-bin-path)
products=$(dirname "$(find .build -path "*/$( [ "$config" = release ] && echo Release || echo Debug )/VoCat_VoCat.bundle" -maxdepth 4 | head -1)")
app=.build/VoCat.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/VoCat" "$app/Contents/MacOS/VoCat"
cp -R "$products/VoCat_VoCat.bundle/Contents/Resources/"*.lproj "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>com.vocat.app</string>
	<key>CFBundleName</key><string>VoCat</string>
	<key>CFBundleExecutable</key><string>VoCat</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>0.0.0-dev</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
	<key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app" >/dev/null
echo "$app"
