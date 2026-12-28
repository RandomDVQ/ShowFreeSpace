#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/tmp .build/module-cache
export TMPDIR="$PWD/.build/tmp"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/DiskSpace.swift Sources/MemorySpace.swift Tests/DiskSpaceTests.swift -o .build/RunTests
REFERENCE="$(.build/RunTests)"
BIN="${SHOWFREESPACE_TEST_BIN:-$PWD/Release/ShowFreeSpace.app/Contents/MacOS/ShowFreeSpace}"
BYTES="$("$BIN" --print-free)"
[[ "$REFERENCE" =~ ^[0-9]+$ && "$BYTES" =~ ^[0-9]+$ ]]
DELTA=$(( BYTES - REFERENCE ))
if (( DELTA < 0 )); then DELTA=$(( -DELTA )); fi
# Available capacity is dynamic, including reclaimable space.
(( DELTA <= 128 * 1024 * 1024 ))
printf 'OK: округление и формат ГБ; приложение — %s Б, эталон — %s Б\n' "$BYTES" "$REFERENCE"
"$BIN" --print-display
"$BIN" --print-menu-tooltips

/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" -D SCANNER_TESTS Sources/FileKind.swift Sources/LargeFileScanner.swift Tests/LargeFileTests.swift -o .build/RunLargeFileTests
.build/RunLargeFileTests
/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/FileKind.swift Sources/LargeFileScanner.swift Sources/LargeFilesWindow.swift Tests/LargeFilesWindowTests.swift -o .build/RunWindowTests
.build/RunWindowTests

/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/DisplaySleep.swift Tests/DisplaySleepTests.swift -o .build/RunDisplaySleepTests
.build/RunDisplaySleepTests

/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/ExternalDisks.swift Tests/ExternalDisksTests.swift -o .build/RunExternalDisksTests
.build/RunExternalDisksTests

/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/PurgeApplication.swift Tests/PurgeApplicationTests.swift -o .build/RunPurgeTests
.build/RunPurgeTests

/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/UpdateChecker.swift Tests/UpdateCheckerTests.swift -o .build/RunUpdateTests
.build/RunUpdateTests

/usr/bin/xcrun swiftc -module-cache-path "$CLANG_MODULE_CACHE_PATH" Sources/MemoryRelief.swift Tests/MemoryReliefTests.swift -o .build/RunMemoryReliefTests
.build/RunMemoryReliefTests
