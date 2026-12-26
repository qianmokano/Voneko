#!/bin/sh
# Builds a release Voneko.app, signs it with Developer ID, notarizes it and
# packages it as a stapled DMG, with the signed appcast.xml that installed apps
# read to find the update.
#
#   VONEKO_VERSION=0.2.0 \
#   VONEKO_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   VONEKO_NOTARY_PROFILE=voneko-notary \
#   VONEKO_RELEASE_NOTES=notes.md \
#   macos/scripts/release.sh                  → macos/Voneko/.build/Voneko-<version>.dmg
#                                               macos/Voneko/.build/appcast.xml
#
# VONEKO_NOTARY_PROFILE names notarytool credentials saved in the keychain once:
#   xcrun notarytool store-credentials voneko-notary --apple-id … --team-id …
#
# VONEKO_RELEASE_NOTES is a Markdown file, shown in the app's update window.
#
# The appcast is signed with the Sparkle key in the login keychain (account
# "voneko"). To restore it from a backup on another Mac:
#   macos/Voneko/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account voneko -f <file>
set -eu
: "${VONEKO_VERSION:?set VONEKO_VERSION, e.g. 0.2.0}"
: "${VONEKO_SIGN_IDENTITY:?set VONEKO_SIGN_IDENTITY to a Developer ID Application identity}"
: "${VONEKO_NOTARY_PROFILE:?set VONEKO_NOTARY_PROFILE to a notarytool keychain profile}"
: "${VONEKO_RELEASE_NOTES:?set VONEKO_RELEASE_NOTES to a Markdown file}"
[ -s "$VONEKO_RELEASE_NOTES" ] || { echo "no release notes in $VONEKO_RELEASE_NOTES" >&2; exit 1; }
if [ -n "${VONEKO_FEED_URL:-}" ]; then
	echo "VONEKO_FEED_URL is for testing updates; unset it for a release" >&2
	exit 1
fi
case $VONEKO_SIGN_IDENTITY in
"Developer ID Application"*) ;;
*) echo "notarization needs a Developer ID Application identity, not: $VONEKO_SIGN_IDENTITY" >&2; exit 1 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
build=$here/../Voneko/.build

if [ -n "$(git -C "$here" status --porcelain)" ]; then
	echo "commit or stash your changes before a release" >&2
	exit 1
fi
# Sparkle compares build numbers, which are commit counts (see build-app.sh), so
# an update is offered only if its count is higher than the last release's.
previous=$(git -C "$here" tag --list 'v*' --sort=-version:refname | head -n 1)
if [ -n "$previous" ] &&
	[ "$(git -C "$here" rev-list --count HEAD)" -le "$(git -C "$here" rev-list --count "$previous")" ]; then
	echo "HEAD has no more commits than $previous, so apps would not see it as an update" >&2
	exit 1
fi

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

# After stapling, which changes the DMG and so its signature.
updates=$stage/updates
mkdir "$updates"
cp "$dmg" "$updates/"
cp "$VONEKO_RELEASE_NOTES" "$updates/Voneko-$VONEKO_VERSION.md"
appcast=$build/appcast.xml
rm -f "$appcast"
"$build/artifacts/sparkle/Sparkle/bin/generate_appcast" --account voneko \
	--embed-release-notes --maximum-deltas 0 \
	--download-url-prefix "https://github.com/qianmokano/Voneko/releases/download/v$VONEKO_VERSION/" \
	-o "$appcast" "$updates"
# Without the private key generate_appcast only warns.
grep -q 'sparkle:edSignature=' "$appcast" || { echo "$appcast has no update signature" >&2; exit 1; }

echo "$dmg"
echo "$appcast"
echo
echo "Publish both files; without appcast.xml in the latest release, update checks fail:"
echo "  gh release create v$VONEKO_VERSION --repo qianmokano/Voneko --title 'Voneko $VONEKO_VERSION' --notes-file '$VONEKO_RELEASE_NOTES' '$dmg' '$appcast'"
