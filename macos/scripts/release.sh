#!/bin/sh
# Builds a release VoCat.app, signs it with Developer ID, notarizes it and
# packages it as a stapled DMG.
#
#   VOCAT_VERSION=0.2.0 \
#   VOCAT_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   VOCAT_NOTARY_PROFILE=vocat-notary \
#   macos/scripts/release.sh                  → macos/VoCat/.build/VoCat-<version>.dmg
#
# VOCAT_NOTARY_PROFILE names notarytool credentials saved in the keychain once:
#   xcrun notarytool store-credentials vocat-notary --apple-id … --team-id …
set -eu
: "${VOCAT_VERSION:?set VOCAT_VERSION, e.g. 0.2.0}"
: "${VOCAT_SIGN_IDENTITY:?set VOCAT_SIGN_IDENTITY to a Developer ID Application identity}"
: "${VOCAT_NOTARY_PROFILE:?set VOCAT_NOTARY_PROFILE to a notarytool keychain profile}"
case $VOCAT_SIGN_IDENTITY in
"Developer ID Application"*) ;;
*) echo "notarization needs a Developer ID Application identity, not: $VOCAT_SIGN_IDENTITY" >&2; exit 1 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
build=$here/../VoCat/.build

VOCAT_VERSION=$VOCAT_VERSION VOCAT_SIGN_IDENTITY=$VOCAT_SIGN_IDENTITY "$here/build-app.sh" release
app=$build/VoCat.app

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
dmg=$build/VoCat-$VOCAT_VERSION.dmg
rm -f "$dmg"
hdiutil create -volname VoCat -srcfolder "$stage" -format UDZO -fs HFS+ "$dmg" >/dev/null
codesign --force --sign "$VOCAT_SIGN_IDENTITY" --timestamp "$dmg"

xcrun notarytool submit "$dmg" --keychain-profile "$VOCAT_NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature -v "$dmg"
echo "$dmg"
