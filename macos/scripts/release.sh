#!/bin/sh
# Builds a release Voneko.app, signs it with Developer ID, notarizes it and
# packages it as a stapled DMG.
#
#   VONEKO_VERSION=0.2.0 \
#   VONEKO_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   VONEKO_NOTARY_PROFILE=voneko-notary \
#   macos/scripts/release.sh                  → macos/Voneko/.build/Voneko-<version>.dmg
#
# VONEKO_NOTARY_PROFILE names notarytool credentials saved in the keychain once:
#   xcrun notarytool store-credentials voneko-notary --apple-id … --team-id …
set -eu
: "${VONEKO_VERSION:?set VONEKO_VERSION, e.g. 0.2.0}"
: "${VONEKO_SIGN_IDENTITY:?set VONEKO_SIGN_IDENTITY to a Developer ID Application identity}"
: "${VONEKO_NOTARY_PROFILE:?set VONEKO_NOTARY_PROFILE to a notarytool keychain profile}"
case $VONEKO_SIGN_IDENTITY in
"Developer ID Application"*) ;;
*) echo "notarization needs a Developer ID Application identity, not: $VONEKO_SIGN_IDENTITY" >&2; exit 1 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
build=$here/../Voneko/.build

VONEKO_VERSION=$VONEKO_VERSION VONEKO_SIGN_IDENTITY=$VONEKO_SIGN_IDENTITY "$here/build-app.sh" release
app=$build/Voneko.app

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
dmg=$build/Voneko-$VONEKO_VERSION.dmg
rm -f "$dmg"
hdiutil create -volname Voneko -srcfolder "$stage" -format UDZO -fs HFS+ "$dmg" >/dev/null
codesign --force --sign "$VONEKO_SIGN_IDENTITY" --timestamp "$dmg"

xcrun notarytool submit "$dmg" --keychain-profile "$VONEKO_NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature -v "$dmg"
echo "$dmg"
