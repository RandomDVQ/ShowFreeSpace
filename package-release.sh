#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="${SHOWFREESPACE_PACKAGE_APP:-$PWD/Release/ShowFreeSpace.app}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
check_archs() {
    local archs; archs="$(/usr/bin/lipo -archs "$1")"
    [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
}
# Stage on the local macOS temporary volume, not in cloud-synced Documents.
STAGE="$(/usr/bin/mktemp -d /private/tmp/ShowFreeSpace-distribution.XXXXXXXX)"
mkdir "$STAGE/dmg"
# Copy only the locally built, signature-sealed data; avoid copying Finder
# and File Provider metadata into a portable distributable.
CLEAN="$STAGE/dmg/ShowFreeSpace.app"
/usr/bin/ditto --norsrc --noextattr "$APP" "$CLEAN"
if /usr/bin/xattr -p com.apple.FinderInfo "$CLEAN" >/dev/null 2>&1; then
    /usr/bin/xattr -d com.apple.FinderInfo "$CLEAN"
fi
/usr/bin/codesign --verify --strict "$CLEAN"
check_archs "$CLEAN/Contents/MacOS/ShowFreeSpace"
/bin/ln -s /Applications "$STAGE/dmg/Applications"
OUT="$PWD/Release/Packages-$VERSION"
mkdir "$OUT"
DMG="$OUT/ShowFreeSpace-$VERSION-macOS-universal.dmg"
ZIP="$OUT/ShowFreeSpace-$VERSION-macOS-universal.zip"
/usr/bin/hdiutil create -quiet -volname "ShowFreeSpace $VERSION" -srcfolder "$STAGE/dmg" -format UDZO "$DMG"
/usr/bin/hdiutil verify "$DMG"
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$CLEAN" "$ZIP"
mkdir "$STAGE/zip-verify"
/usr/bin/ditto -x -k --norsrc --noextattr "$ZIP" "$STAGE/zip-verify"
EXTRACTED="$STAGE/zip-verify/ShowFreeSpace.app"
if /usr/bin/xattr -p com.apple.FinderInfo "$EXTRACTED" >/dev/null 2>&1; then
    /usr/bin/xattr -d com.apple.FinderInfo "$EXTRACTED"
fi
/usr/bin/codesign --verify --strict "$EXTRACTED"
check_archs "$EXTRACTED/Contents/MacOS/ShowFreeSpace"
(cd "$OUT" && /usr/bin/shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" > SHA256SUMS.txt)
printf '%s\n' "$OUT"
