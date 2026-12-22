#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="$PWD/Release/ShowFreeSpace.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
/usr/bin/codesign --verify --strict "$APP"
check_archs() {
 local archs; archs="$(/usr/bin/lipo -archs "$1")"
 [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
}
check_archs "$APP/Contents/MacOS/ShowFreeSpace"
OUT="$PWD/Release/Packages-$VERSION"
mkdir "$OUT"
STAGE="$(/usr/bin/mktemp -d "$PWD/.build/distribution.XXXXXXXX")"
mkdir "$STAGE/dmg"
/usr/bin/ditto "$APP" "$STAGE/dmg/ShowFreeSpace.app"
/bin/ln -s /Applications "$STAGE/dmg/Applications"
# A compressed read-only image, standard drag-to-Applications install.
DMG="$OUT/ShowFreeSpace-$VERSION-macOS-universal.dmg"
ZIP="$OUT/ShowFreeSpace-$VERSION-macOS-universal.zip"
/usr/bin/hdiutil create -quiet -volname "ShowFreeSpace $VERSION" -srcfolder "$STAGE/dmg" -format UDZO "$DMG"
/usr/bin/hdiutil verify "$DMG"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
mkdir "$STAGE/zip-verify"
/usr/bin/ditto -x -k "$ZIP" "$STAGE/zip-verify"
/usr/bin/codesign --verify --strict "$STAGE/zip-verify/ShowFreeSpace.app"
check_archs "$STAGE/zip-verify/ShowFreeSpace.app/Contents/MacOS/ShowFreeSpace"
(cd "$OUT" && /usr/bin/shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > SHA256SUMS.txt)
printf '%s\n' "$OUT"
