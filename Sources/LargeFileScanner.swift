import Darwin
import Foundation

struct FileStamp: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let bytes: Int64
    let seconds: Int
    let nanoseconds: Int

    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
        bytes = value.st_size
        seconds = value.st_mtimespec.tv_sec
        nanoseconds = value.st_mtimespec.tv_nsec
    }
}

struct LargeFile: Sendable {
    let url: URL
    let allocatedBytes: UInt64
    let modified: Date
    let stamp: FileStamp
    let trashScope: URL?
    var kind: FileKind { FileKind.guess(url) }
}

enum ScanError: LocalizedError {
    case unsupportedFolder, cannotList, changed
    var errorDescription: String? {
        switch self {
        case .unsupportedFolder: return "Выбери обычную папку на локальном диске, вне системных папок и синхронизации."
        case .cannotList: return "Не удалось прочитать папку. Проверь разрешения macOS."
        case .changed: return "Файл изменился или больше не доступен. Выполни поиск ещё раз."
        }
    }
}

struct LargeFileScan: Sendable {
    let root: URL
    let files: [LargeFile]
    let matches: Int
    let unreadable: Int
}

struct LargeFileInventory: Sendable {
    let folders: Int
    let files: [LargeFile]
    let matches: Int
    let unreadable: Int
}

enum ScanPolicy {
    case standard
#if SCANNER_TESTS
    // Keeps temporary synthetic files testable when the checkout itself is synced.
    case fixture
#endif

    func isCloud(_ values: URLResourceValues) -> Bool {
#if SCANNER_TESTS
        if self == .fixture { return false }
#endif
        return values.isUbiquitousItem == true
    }
}

enum LargeFileScanner {
    private static let forbiddenNames: Set<String> = [
        "library", "cloudstorage", "mobile documents", "dropbox", "nextcloud", "owncloud", "syncthing",
        "resilio sync", "node_modules", "pods", "deriveddata", "папка яндекс.диска", "яндекс.диск",
        "onedrive", "google drive", "yandex disk", "yandex.disk"
    ]
    private static let bundleExtensions: Set<String> = [
        "app", "bundle", "framework", "photoslibrary", "photolibrary", "migratedphotolibrary",
        "imovielibrary", "fcpbundle", "musiclibrary", "pvm", "utm", "vmwarevm", "vbox", "backupbundle",
        "sparsebundle", "sparseimage", "vmdk", "vdi", "vhd", "vhdx", "qcow2"
    ]
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .totalFileAllocatedSizeKey
    ]

    private static func metadata(_ url: URL) throws -> stat {
        var value = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return Int32(-1) }
            return Darwin.lstat(path, &value)
        }) == 0 else { throw ScanError.changed }
        return value
    }

    private static func type(_ info: stat) -> mode_t { info.st_mode & S_IFMT }
    private static func excludes(_ url: URL) -> Bool {
        let n = url.lastPathComponent.lowercased()
        return n.hasPrefix(".") || forbiddenNames.contains(n) || n.hasPrefix("onedrive-") ||
            n.hasPrefix("onedrive –") || n.hasPrefix("dropbox (") || bundleExtensions.contains(url.pathExtension.lowercased())
    }

    private static func syncMarked(_ url: URL) -> Bool {
        [".dropbox", ".stfolder", ".sync", ".owncloudsync.log", ".nextcloudsync.log"].contains {
            FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path)
        }
    }

    private static func protected(_ url: URL) -> Bool {
        let path = url.path
        if ["/", "/Users", "/Volumes", "/Users/Shared", NSHomeDirectory()].contains(path) { return true }
        return ["/System", "/Library", "/Applications", "/private", "/usr", "/bin", "/sbin", "/dev", "/opt"].contains {
            path == $0 || path.hasPrefix($0 + "/")
        }
    }

    static func checkedRoot(_ folder: URL, policy: ScanPolicy = .standard) throws -> URL {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard root.isFileURL, !protected(root), type(try metadata(root)) == S_IFDIR,
              try root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true
        else { throw ScanError.unsupportedFolder }
        var ancestor = root
        while ancestor.path != "/" {
            if excludes(ancestor) || (ancestor.path != NSHomeDirectory() && syncMarked(ancestor)) { throw ScanError.unsupportedFolder }
            let values = try ancestor.resourceValues(forKeys: [.isUbiquitousItemKey, .isPackageKey])
            if policy.isCloud(values) || values.isPackage == true { throw ScanError.unsupportedFolder }
            ancestor.deleteLastPathComponent()
        }
        return root
    }

    static func defaultRoots() -> [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let shared = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
        let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeIsLocalKey, .volumeIsBrowsableKey],
            options: [.skipHiddenVolumes]) ?? []
        let external = mounted.filter { url in
            let raw = url.standardizedFileURL
            let path = raw.resolvingSymlinksInPath().path
            guard path.hasPrefix("/Volumes/"), path == raw.path,
                  !path.lowercased().contains("time machine"),
                  let values = try? raw.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsBrowsableKey])
            else { return false }
            return values.volumeIsLocal == true && values.volumeIsBrowsable != false
        }
        return [home, shared] + external
    }

    private static let inventoryNames: Set<String> = [".trash", ".trashes", ".ssh", ".gnupg", ".aws", ".git",
        ".spotlight-v100", ".fseventsd", "backups.backupdb", "time machine backups"]
    private static let inventoryPackages = bundleExtensions.subtracting(
        ["vmdk", "vdi", "vhd", "vhdx", "qcow2", "sparseimage"]
    )

    private static func inventoryExcluded(_ url: URL) -> Bool {
        inventoryNames.contains(url.lastPathComponent.lowercased()) || inventoryPackages.contains(url.pathExtension.lowercased())
    }

    private static func sorted(_ files: [LargeFile]) -> [LargeFile] {
        files.sorted {
            if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }

    static func inventory(roots: [URL]? = nil, minimumBytes: UInt64 = 100_000_000,
                          limit: Int = 500, policy: ScanPolicy = .standard) throws -> LargeFileInventory {
        precondition(limit > 0 && limit <= 500)
        var folders = 0, unreadable = 0, matches = 0
        var results: [LargeFile] = []
        var visited: Set<String> = []
        let rootList = roots ?? defaultRoots()
        for candidate in rootList {
            try Task.checkCancellation()
            let root = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard visited.insert(root.path).inserted else { continue }
            do {
                let scan = try scanInventoryRoot(root, minimumBytes: minimumBytes, limit: limit, policy: policy)
                folders += 1
                unreadable += scan.unreadable
                matches += scan.matches
                results = Array(sorted(results + scan.files).prefix(limit))
            } catch is CancellationError { throw CancellationError() }
            catch { unreadable += 1 }
        }
        return .init(folders: folders, files: results, matches: matches, unreadable: unreadable)
    }

    private static func scanInventoryRoot(_ root: URL, minimumBytes: UInt64, limit: Int,
                                          policy: ScanPolicy) throws -> LargeFileScan {
        guard root.path != "/", !inventoryExcluded(root), type(try metadata(root)) == S_IFDIR,
              try root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true
        else { throw ScanError.unsupportedFolder }
        let rootDevice = try metadata(root).st_dev
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var pending = [root]
        var unreadable = 0, matches = 0
        var results: [LargeFile] = []
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            let children: [URL]
            do {
                let current = try metadata(directory)
                guard type(current) == S_IFDIR, current.st_dev == rootDevice,
                      directory.path == directory.resolvingSymlinksInPath().path else { continue }
                children = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isPackageKey], options: [])
            } catch { unreadable += 1; continue }
            for url in children {
                try Task.checkCancellation()
                if inventoryExcluded(url) { continue }
                do {
                    let info = try metadata(url)
                    guard info.st_dev == rootDevice else { continue }
                    if type(info) == S_IFDIR {
                        if try url.resourceValues(forKeys: [.isPackageKey]).isPackage != true { pending.append(url) }
                        continue
                    }
                    guard type(info) == S_IFREG else { continue }
                    // Metadata only: placeholders with no local blocks don't pass the size filter.
                    let occupied = UInt64(max(0, info.st_blocks)) * 512
                    guard occupied >= minimumBytes else { continue }
                    let scope: URL?
                    if url.path.hasPrefix(home + "/"), info.st_nlink == 1, !excludes(url),
                       let flags = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .isPackageKey]),
                       !policy.isCloud(flags), flags.isPackage != true,
                       let checked = try? checkedRoot(directory, policy: policy), checked.path == directory.path {
                        scope = checked
                    } else { scope = nil }
                    matches += 1
                    results.append(.init(url: url, allocatedBytes: occupied,
                        modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)), stamp: FileStamp(info),
                        trashScope: scope))
                    if results.count >= limit * 2 { results = Array(sorted(results).prefix(limit)) }
                } catch { unreadable += 1 }
            }
        }
        return .init(root: root, files: Array(sorted(results).prefix(limit)), matches: matches, unreadable: unreadable)
    }

    static func scan(_ folder: URL, minimumBytes: UInt64, limit: Int = 500,
                     policy: ScanPolicy = .standard) throws -> LargeFileScan {
        precondition(limit > 0 && limit <= 500)
        let root = try checkedRoot(folder, policy: policy)
        let rootDevice = try metadata(root).st_dev
        var unreadable = 0
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in unreadable += 1; return !Task.isCancelled }
        ) else { throw ScanError.cannotList }
        var matches = 0
        var results: [LargeFile] = []
        for case let url as URL in walker {
            try Task.checkCancellation()
            do {
                if excludes(url) { walker.skipDescendants(); continue }
                let info = try metadata(url)
                if info.st_dev != rootDevice || type(info) == S_IFLNK {
                    walker.skipDescendants(); continue
                }
                let values = try url.resourceValues(forKeys: keys)
                if policy.isCloud(values) || values.isPackage == true ||
                    (type(info) == S_IFDIR && syncMarked(url)) {
                    walker.skipDescendants(); continue
                }
                guard type(info) == S_IFREG else { continue }
                let fromBlocks = UInt64(max(0, info.st_blocks)) * 512
                let occupied = values.totalFileAllocatedSize.map { UInt64(max(0, $0)) } ?? fromBlocks
                guard occupied >= minimumBytes else { continue }
                matches += 1
                results.append(.init(url: url, allocatedBytes: occupied,
                    modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)), stamp: FileStamp(info),
                    trashScope: root))
                if results.count >= limit * 2 { results = Array(sorted(results).prefix(limit)) }
            } catch { unreadable += 1; walker.skipDescendants() }
        }
        try Task.checkCancellation()
        return .init(root: root, files: Array(sorted(results).prefix(limit)), matches: matches, unreadable: unreadable)
    }

    static func checkForTrash(_ file: LargeFile, in folder: URL, policy: ScanPolicy = .standard) throws {
        let root = try checkedRoot(folder, policy: policy)
        let url = file.url.standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"), url == url.resolvingSymlinksInPath(),
              !excludes(url), try checkedRoot(url.deletingLastPathComponent(), policy: policy) == url.deletingLastPathComponent()
        else { throw ScanError.changed }
        let info = try metadata(url)
        let values = try url.resourceValues(forKeys: keys)
        guard type(info) == S_IFREG, info.st_nlink == 1, FileStamp(info) == file.stamp,
              try info.st_dev == metadata(root).st_dev, !policy.isCloud(values),
              values.isPackage != true, values.isSymbolicLink != true
        else { throw ScanError.changed }
    }

    static func moveToTrash(_ file: LargeFile, in folder: URL) throws {
        try checkForTrash(file, in: folder)
        try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
    }
}
