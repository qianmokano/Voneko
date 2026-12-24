#!/bin/sh
# Builds VoCat.app: the SwiftUI app, the Go daemon (vocat) and privileged
# helper (vocat-netd), libusb, the launchd plists SMAppService registers, and
# the licence files. Everything is signed inside out.
#
#   macos/scripts/build-app.sh [debug|release]      → macos/VoCat/.build/VoCat.app
#
# Environment:
#   VOCAT_SIGN_IDENTITY  codesign identity. Default: the first "Developer ID
#                        Application" identity, else "Apple Development", else
#                        ad-hoc ("-"). An ad-hoc helper refuses to start without
#                        -allow-uid, so background services need a real identity.
#   VOCAT_VERSION        version string (default 0.1.0-dev)
#
#   VOCAT_LIBUSB_BUILD_HOST  ssh host to compile libusb on (see build-libusb.sh)
#
# Builds for this Mac's architecture only.
set -eu
config=${1:-debug}
case $config in debug | release) ;; *) echo "usage: $0 [debug|release]" >&2; exit 2 ;; esac
repo=$(cd "$(dirname "$0")/../.." && pwd)
package=$repo/macos/VoCat
version=${VOCAT_VERSION:-0.1.0-dev}
# Oldest macOS the bundle runs on; keep in step with VoCat/Package.swift.
min_macos=15.0
build_number=$(git -C "$repo" rev-list --count HEAD 2>/dev/null || echo 1)

identity=${VOCAT_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
	identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
	if echo "$identities" | grep -q '"Developer ID Application'; then
		identity="Developer ID Application"
	elif echo "$identities" | grep -q '"Apple Development'; then
		identity="Apple Development"
	else
		identity=-
	fi
fi

# SwiftUI app.
(cd "$package" && swift build -c "$config" --product VoCat)
bin=$(cd "$package" && swift build -c "$config" --show-bin-path)

# libusb, built for min_macos.
MACOSX_DEPLOYMENT_TARGET=$min_macos "$repo/macos/scripts/build-libusb.sh"

# Go binaries. The version flags and libusb's location go through CGO_* as well
# because Go's build cache key covers those, but not MACOSX_DEPLOYMENT_TARGET
# or what pkg-config returns.
export MACOSX_DEPLOYMENT_TARGET=$min_macos
export CGO_CFLAGS="-O2 -g -mmacosx-version-min=$min_macos -Werror=unguarded-availability-new"
export CGO_LDFLAGS="-O2 -g -mmacosx-version-min=$min_macos '-L$package/.build/libusb/lib'"
export PKG_CONFIG_PATH="$package/.build/libusb/lib/pkgconfig"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ldflags="-X vocat/internal/buildinfo.Version=$version -X vocat/internal/buildinfo.BuildTime=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
(cd "$repo" && CGO_ENABLED=1 go build -trimpath -ldflags "$ldflags" -o "$stage/vocat" ./cmd/vocat)
(cd "$repo" && CGO_ENABLED=1 go build -trimpath -ldflags "$ldflags" -o "$stage/vocat-netd" ./cmd/vocat-netd)

app=$package/.build/VoCat.app
contents=$app/Contents
rm -rf "$app"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Frameworks" "$contents/Resources" \
	"$contents/Library/LaunchAgents" "$contents/Library/LaunchDaemons"
cp "$bin/VoCat" "$contents/MacOS/VoCat"
cp "$stage/vocat" "$contents/Helpers/vocat"
cp "$stage/vocat-netd" "$contents/Helpers/vocat-netd"
# Compile the string catalog into the main bundle, where SwiftUI looks up
# strings. (Only Swift Build compiles it; the native build system copies the
# raw catalog.)
xcrun xcstringstool compile "$package/Sources/VoCat/Resources/Localizable.xcstrings" --output-directory "$contents/Resources"
ls -d "$contents/Resources/"*.lproj >/dev/null
# Compile the app icon: Assets.car holds the layered icon for macOS 26 and later,
# AppIcon.icns the flat one for macOS 15.
xcrun actool "$package/AppIcon.icon" --compile "$contents/Resources" --app-icon AppIcon \
	--platform macosx --target-device mac --minimum-deployment-target "$min_macos" \
	--output-partial-info-plist "$stage/icon.plist" \
	--output-format human-readable-text --errors --warnings
for f in Assets.car AppIcon.icns; do
	test -e "$contents/Resources/$f" || { echo "actool did not produce $f" >&2; exit 1; }
done
cp "$repo/macos/launchd/bundle/com.vocat.agent.plist" "$contents/Library/LaunchAgents/"
cp "$repo/macos/launchd/bundle/com.vocat.netd.plist" "$contents/Library/LaunchDaemons/"
mkdir -p "$contents/Resources/Licenses"
cp "$repo/LICENSE" "$repo/NOTICE" "$contents/Resources/Licenses/"
cp "$repo/LICENSES/"* "$contents/Resources/Licenses/"

# libusb is LGPL-2.1: ship it as a separate dylib that vocat loads from the
# bundle, so it can be replaced.
libusb=$(otool -L "$contents/Helpers/vocat" | awk '/libusb/ {print $1}')
if [ -n "$libusb" ]; then
	name=$(basename "$libusb")
	cp "$libusb" "$contents/Frameworks/$name"
	chmod u+w "$contents/Frameworks/$name"
	install_name_tool -id "@rpath/$name" "$contents/Frameworks/$name"
	install_name_tool -change "$libusb" "@executable_path/../Frameworks/$name" "$contents/Helpers/vocat"
fi

cat >"$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>com.vocat.app</string>
	<key>CFBundleName</key><string>VoCat</string>
	<key>CFBundleDisplayName</key><string>VoCat</string>
	<key>CFBundleExecutable</key><string>VoCat</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>CFBundleVersion</key><string>$build_number</string>
	<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
	<key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
	<key>LSMinimumSystemVersion</key><string>$min_macos</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSHumanReadableCopyright</key><string>Licensed under the terms in Contents/Resources/Licenses.</string>
</dict>
</plist>
PLIST

# Everything in the bundle must run on min_macos.
for binary in "$contents/MacOS/"* "$contents/Helpers/"* "$contents/Frameworks/"*.dylib; do
	[ -e "$binary" ] || continue
	minos=$(vtool -show-build "$binary" | awk '$1 == "minos" {print $2}')
	if [ "$minos" != "$min_macos" ]; then
		echo "$binary targets macOS ${minos:-unknown}, want $min_macos" >&2
		exit 1
	fi
done

# Sign inside out. The hardened runtime's library validation needs a team
# signature, so ad-hoc builds go without it.
if [ "$identity" = - ]; then
	options=""
	timestamp=--timestamp=none
else
	options="--options runtime"
	case $identity in "Developer ID"*) timestamp=--timestamp ;; *) timestamp=--timestamp=none ;; esac
fi
sign() { codesign --force --sign "$identity" $options $timestamp "$@"; }
for dylib in "$contents/Frameworks/"*.dylib; do
	[ -e "$dylib" ] && sign "$dylib"
done
sign --identifier com.vocat.agent "$contents/Helpers/vocat"
sign --identifier com.vocat.netd "$contents/Helpers/vocat-netd"
sign --identifier com.vocat.app "$app"
codesign --verify --strict --deep "$app"

team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
echo "$app (signed by: $identity${team:+, team $team})"
