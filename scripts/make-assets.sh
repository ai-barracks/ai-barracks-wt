#!/usr/bin/env bash
# Makes the three files of a release from the release app
# (VARIANT=release ./scripts/package-app.sh): a DMG with an /Applications link
# for a first install, and the archive and SHA256SUMS the app updates itself
# from. The names are the ones UpdateFeed looks for. Publishing is separate.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
NAME="AI Barracks WatchTower.app"
APP="$ROOT/dist/$NAME"
FILE="AI-Barracks-WatchTower-$VERSION"

[[ -d "$APP" ]] || { echo "build first: VARIANT=release ./scripts/package-app.sh" >&2; exit 1; }
BUILT="$(/usr/libexec/PlistBuddy -c 'Print :AIBVersionLabel' "$APP/Contents/Info.plist")"
[[ "$BUILT" == "$VERSION" ]] || { echo "dist has $BUILT, VERSION says $VERSION: build again" >&2; exit 1; }
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/aibwt-assets.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/dmg"
cp -R "$APP" "$STAGE/dmg/"
ln -s /Applications "$STAGE/dmg/Applications"
rm -f "$ROOT/dist/$FILE.dmg" "$ROOT/dist/$FILE.app.tar.gz"
hdiutil create -volname "aibwt $VERSION" -srcfolder "$STAGE/dmg" -format UDZO -ov "$ROOT/dist/$FILE.dmg" >/dev/null
# No AppleDouble files: they would break the signature.
COPYFILE_DISABLE=1 tar -czf "$ROOT/dist/$FILE.app.tar.gz" -C "$ROOT/dist" "$NAME"
cd "$ROOT/dist"
shasum -a 256 "$FILE.dmg" "$FILE.app.tar.gz" | tee "SHA256SUMS-$VERSION.txt"
