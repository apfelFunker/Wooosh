#!/bin/bash
#
# Builds Wooosh.app as a universal binary, signs it with Developer ID,
# notarises it and staples the ticket. The result lands in ./dist.
#
# Set this first — the team ID deliberately does not live in the repository:
#
#   export DEVELOPMENT_TEAM=XXXXXXXXXX
#
# (Apple Developer -> Membership details -> Team ID.)
#
# Once per machine, so that notarising runs without asking:
#
#   xcrun notarytool store-credentials "wooosh-notary" \
#       --apple-id YOUR@APPLE.ID --team-id $DEVELOPMENT_TEAM
#
# That asks for an app-specific password (appleid.apple.com -> Sign-In and
# Security -> App-Specific Passwords) and keeps it in the keychain. Without the
# profile the script still builds a signed app, but skips notarising and says
# so plainly.

set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

TEAM_ID="${DEVELOPMENT_TEAM:-}"
# NOTARY_PROFILE=none skips notarising, for a quick signed build to try out.
NOTARY_PROFILE="${NOTARY_PROFILE:-wooosh-notary}"

if [ -z "$TEAM_ID" ]; then
	cat >&2 <<'EOF'
DEVELOPMENT_TEAM is not set.

  export DEVELOPMENT_TEAM=XXXXXXXXXX

The team ID is in Apple Developer under "Membership details". It is not kept in
the repository, so that a fork cannot sign with it by accident.
EOF
	exit 1
fi
VERSION=$(grep 'MARKETING_VERSION:' project.yml | head -1 | sed 's/.*"\(.*\)".*/\1/')

DIST="$DIR/dist"
APP="$DIST/Wooosh.app"
ZIP="$DIST/Wooosh-$VERSION.zip"
DMG="$DIST/Wooosh-$VERSION.dmg"

echo "==> Wooosh $VERSION"

command -v xcodegen >/dev/null || { echo "xcodegen is missing: brew install xcodegen" >&2; exit 1; }

echo "==> Taking the icon from ../Icon"
rm -rf Resources/schild.icon
cp -R ../Icon/schild.icon Resources/

echo "==> Generating the project"
xcodegen generate >/dev/null

echo "==> Archiving (arm64 + x86_64)"
rm -rf "$DIST" .build
xcodebuild archive \
	-project Wooosh.xcodeproj \
	-scheme Wooosh \
	-configuration Release \
	-archivePath .build/Wooosh.xcarchive \
	-derivedDataPath .build/dd \
	DEVELOPMENT_TEAM="$TEAM_ID" \
	ARCHS="arm64 x86_64" \
	ONLY_ACTIVE_ARCH=NO \
	-allowProvisioningUpdates >/dev/null

# Signing happens on export, not on build: with automatic signing, Xcode
# refuses a manually set Developer ID identity. The export re-signs the archive
# with "Developer ID Application".
echo "==> Exporting with Developer ID"
# The team ID is filled in only here, so that it appears nowhere in the repo.
sed "s/__TEAM_ID__/$TEAM_ID/" ExportOptions.plist > .build/ExportOptions.plist
xcodebuild -exportArchive \
	-archivePath .build/Wooosh.xcarchive \
	-exportOptionsPlist .build/ExportOptions.plist \
	-exportPath .build/export \
	-allowProvisioningUpdates >/dev/null

mkdir -p "$DIST"
cp -R .build/export/Wooosh.app "$APP"

echo "==> Checking"
lipo -info "$APP/Contents/MacOS/Wooosh"

# Into a variable, not through a pipe: `grep -q` leaves on its first match,
# codesign gets SIGPIPE, and `set -o pipefail` would take that for an error —
# the check would fail precisely when it holds.
SIGNATURE=$(codesign -dv --verbose=4 "$APP" 2>&1)
echo "$SIGNATURE" | grep -E "^Authority=Developer ID|^TeamIdentifier"

case "$SIGNATURE" in
	*"Authority=Developer ID Application"*) ;;
	*) echo "Not signed with Developer ID." >&2; exit 1 ;;
esac

# Notarising requires the hardened runtime. Without it the upload is accepted
# and turned down minutes later — stopping here is cheaper.
case "$SIGNATURE" in
	*"(runtime)"*) ;;
	*) echo "Hardened runtime missing — notarising would fail." >&2; exit 1 ;;
esac

# --- Notarising --------------------------------------------------------------
#
# Two rounds. The app goes first, packed in a zip, so its ticket can be stapled
# to it before it goes into the disk image. Then the image goes, so that it
# carries a ticket of its own and opens without a word from Gatekeeper.

notarise() {
	local file="$1" log="$2"
	echo "==> Notarising $(basename "$file") (usually 1 to 5 minutes)"
	if ! xcrun notarytool submit "$file" \
		--keychain-profile "$NOTARY_PROFILE" \
		--wait 2>&1 | tee "$log"; then
		echo "Notarising failed — see $log" >&2
		return 1
	fi
	if ! grep -q "status: Accepted" "$log"; then
		echo "Notarising was not accepted. Details:" >&2
		local submission
		submission=$(grep -m1 "id:" "$log" | awk '{print $2}')
		[ -n "$submission" ] && xcrun notarytool log "$submission" \
			--keychain-profile "$NOTARY_PROFILE" >&2
		return 1
	fi
}

HAVE_NOTARY=1
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
	HAVE_NOTARY=0
	cat >&2 <<NOTE

──────────────────────────────────────────────────────────────────────
  Notarising skipped — no credentials stored

  The app is signed with Developer ID, but it is not notarised.
  Gatekeeper keeps blocking it.

  Set it up once:

    xcrun notarytool store-credentials "$NOTARY_PROFILE" \\
        --apple-id YOUR@APPLE.ID --team-id $TEAM_ID

  Then run this script again.
──────────────────────────────────────────────────────────────────────

NOTE
fi

echo "==> Packing"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [ "$HAVE_NOTARY" = 1 ]; then
	notarise "$ZIP" .build/notary-app.log
	echo "==> Stapling the ticket to the app"
	xcrun stapler staple "$APP"
	# Pack again — the first zip still holds the app without its ticket.
	rm -f "$ZIP"
	ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
fi

# What a download hands you: the app, and the folder it belongs in. Nothing
# more is needed, and nothing more can go wrong.
echo "==> Building the disk image"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/Wooosh.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Wooosh $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

# A signature on the image is welcome but not always possible: codesign(1)
# cannot see a Developer ID identity that Xcode keeps in the data protection
# keychain (see the README). The image is notarised either way, and the app
# inside carries its own stapled ticket.
echo "==> Signing the image"
if codesign --force --timestamp --sign "Developer ID Application" "$DMG" 2>/dev/null; then
	codesign -dv --verbose=2 "$DMG" 2>&1 | grep -E "^Authority=Developer ID|^TeamIdentifier"
else
	echo "    codesign cannot reach the Developer ID identity — the image stays unsigned"
fi

if [ "$HAVE_NOTARY" = 1 ]; then
	notarise "$DMG" .build/notary-dmg.log
	echo "==> Stapling the ticket to the image"
	xcrun stapler staple "$DMG"
fi

echo "==> Gatekeeper's verdict"
spctl -a -vv "$APP" 2>&1 | tail -3 || true
xcrun stapler validate "$APP" || true
xcrun stapler validate "$DMG" || true

echo ""
echo "Done: $DMG"
shasum -a 256 "$DMG" "$ZIP"
