#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
# Reuse the local identity where configured. Ad-hoc is an explicit choice.
SIGN_CERT="$ROOT/Resources/ShowFreeSpaceLocalSigning.cer"
SIGN_ID=""
REQUIREMENT=""
if [[ "${SHOWFREESPACE_SIGN_ADHOC:-0}" == 1 ]]; then
    SIGN_ID="-"
    echo "Явно выбрана временная подпись ad-hoc." >&2
elif [[ -f "$SIGN_CERT" ]]; then
    SIGN_ID="$(/usr/bin/openssl x509 -inform der -in "$SIGN_CERT" -noout -fingerprint -sha1 | /usr/bin/awk -F= '{gsub(":", "", $2); print $2}')"
elif [[ -n "${SHOWFREESPACE_SIGN_IDENTITY:-}" ]]; then
    SIGN_ID="$SHOWFREESPACE_SIGN_IDENTITY"
else
    echo "Нет сертификата. Для местной тестовой сборки явно укажите SHOWFREESPACE_SIGN_ADHOC=1." >&2; exit 1
fi
if [[ "$SIGN_ID" != "-" ]]; then
    if [[ ! "$SIGN_ID" =~ ^[0-9A-Fa-f]{40}$ ]] || ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -Fq "$SIGN_ID"; then
        echo "Постоянная подпись ShowFreeSpace не найдена в Связке ключей. Ad-hoc не используется." >&2; exit 1
    fi
    REQUIREMENT="$(printf 'identifier "local.ShowFreeSpace" and certificate leaf = H"%s"' "$SIGN_ID")"
fi
mkdir -p .build/tmp .build/module-cache Release
export TMPDIR="$ROOT/.build/tmp"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/module-cache"
SDK="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
export MACOSX_DEPLOYMENT_TARGET=13.0
STAGE_ROOT="$(/usr/bin/mktemp -d "$ROOT/.build/stage.XXXXXXXX")"
STAGE="$STAGE_ROOT/application"
APP="$ROOT/Release/ShowFreeSpace.app"
if [[ "${SHOWFREESPACE_UNIVERSAL:-0}" == 1 ]]; then
    for ARCH in arm64 x86_64; do
        CACHE="$ROOT/.build/module-cache-$ARCH"
        mkdir -p "$CACHE"
        /usr/bin/xcrun swiftc -sdk "$SDK" -target "$ARCH-apple-macosx13.0" -O -module-cache-path "$CACHE" Sources/*.swift -o "$STAGE_ROOT/ShowFreeSpace-$ARCH"
    done
    /usr/bin/lipo -create "$STAGE_ROOT/ShowFreeSpace-arm64" "$STAGE_ROOT/ShowFreeSpace-x86_64" -output "$STAGE_ROOT/ShowFreeSpace"
else
    /usr/bin/xcrun swiftc -sdk "$SDK" -O -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/*.swift -o "$STAGE_ROOT/ShowFreeSpace"
fi
mkdir -p "$STAGE/Contents/MacOS"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"
/usr/bin/plutil -lint "$STAGE/Contents/Info.plist"
/bin/mv "$STAGE_ROOT/ShowFreeSpace" "$STAGE/Contents/MacOS/ShowFreeSpace"
if /usr/bin/xattr -p com.apple.FinderInfo "$STAGE" >/dev/null 2>&1; then
    /usr/bin/xattr -d com.apple.FinderInfo "$STAGE"
fi
verify_bundle() {
    if [[ "$SIGN_ID" == "-" ]]; then /usr/bin/codesign --verify --strict "$1"
    else /usr/bin/codesign --verify --strict -R="$REQUIREMENT" "$1"; fi
}
if [[ "$SIGN_ID" == "-" ]]; then
    /usr/bin/codesign --force --timestamp=none --sign - "$STAGE"
else
    /usr/bin/codesign --force --timestamp=none --sign "$SIGN_ID" --requirements "=designated => $REQUIREMENT" "$STAGE"
fi
verify_bundle "$STAGE"
if [[ "${SHOWFREESPACE_STAGE_ONLY:-0}" == 1 ]]; then
    printf "%s\n" "$STAGE"
    exit 0
fi
if /usr/bin/pgrep -f "^$APP/Contents/MacOS/ShowFreeSpace( |$)" >/dev/null; then
    echo "Выйди из ShowFreeSpace через его меню перед заменой сборки." >&2; exit 1
fi
if [[ -d "$APP" ]]; then
    BACKUP="$(/usr/bin/mktemp -d "$ROOT/.build/previous.XXXXXXXX")"
    /bin/mv "$APP" "$BACKUP/ShowFreeSpace.app"
fi
if ! /bin/mv "$STAGE" "$APP"; then
    if [[ -n "${BACKUP:-}" ]]; then /bin/mv "$BACKUP/ShowFreeSpace.app" "$APP"; fi
    exit 1
fi
if /usr/bin/xattr -p com.apple.FinderInfo "$APP" >/dev/null 2>&1; then
    /usr/bin/xattr -d com.apple.FinderInfo "$APP"
fi
verify_bundle "$APP"
printf '%s\n' "$APP"
