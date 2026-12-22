import Foundation
import IOKit

struct ExternalDisk: Equatable, Sendable {
    let identifier: String
    let registryID: UInt64
    let name: String
    var mountPoints: [String] = []
    var number: Int { Int(identifier.dropFirst(4)) ?? Int.max }
}

enum EjectionTiming {
    static func valid(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0, value < 1_000_000_000 else { return nil }
        return value
    }

    // Only the last smoothed estimate is persisted: first sample, then 50/50.
    static func updatedAverage(previous: TimeInterval?, duration: TimeInterval) -> TimeInterval? {
        guard let sample = valid(duration) else { return valid(previous) }
        return valid(previous).map { ($0 + sample) / 2 } ?? sample
    }

    static func countdown(start: TimeInterval, estimate: TimeInterval?, now: TimeInterval) -> String {
        guard let estimate = valid(estimate) else { return "первый замер" }
        let remaining = estimate - max(0, now - start)
        guard remaining > 0 else { return "дольше обычного" }
        let seconds = Int(ceil(remaining))
        if seconds < 60 { return "осталось ~\(seconds) с" }
        let minutes = seconds / 60
        let tail = seconds % 60
        return "осталось ~\(minutes) мин \(tail) с"
    }
}

struct ExternalDiskMenuState {
    private struct Timing {
        let start: TimeInterval
        let estimate: TimeInterval?
    }
    private(set) var disks: [ExternalDisk] = []
    private(set) var ejecting: [UInt64: ExternalDisk] = [:]
    private var timings: [UInt64: Timing] = [:]
    private var retry: [UInt64: ExternalDisk] = [:]
    var rows: [ExternalDisk] {
        let pending = Array(ejecting.values)
        // diskutil can still list an external enclosure after a successful eject.
        // Its volumes are no longer mounted, so do not offer repeated eject actions.
        // A failed attempt can leave a partly unmounted disk: keep that specific retry.
        let visible = disks.compactMap { disk -> ExternalDisk? in
            guard ejecting[disk.registryID] == nil else { return nil }
            if !disk.mountPoints.isEmpty { return disk }
            return retry[disk.registryID]
        }
        return (visible + pending).sorted { $0.number < $1.number }
    }
    mutating func update(_ disks: [ExternalDisk]) {
        self.disks = disks
        let connected = Set(disks.map(\.registryID))
        retry = retry.filter { connected.contains($0.key) }
    }
    mutating func begin(_ disk: ExternalDisk,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                        estimate: TimeInterval? = nil) -> Bool {
        guard rows.contains(disk), ejecting[disk.registryID] == nil else { return false }
        ejecting[disk.registryID] = disk
        timings[disk.registryID] = Timing(start: now, estimate: EjectionTiming.valid(estimate))
        return true
    }
    @discardableResult
    mutating func finish(_ disk: ExternalDisk, success: Bool,
                         now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
        ejecting.removeValue(forKey: disk.registryID)
        let timing = timings.removeValue(forKey: disk.registryID)
        if success {
            retry.removeValue(forKey: disk.registryID)
            disks.removeAll { $0.registryID == disk.registryID }
        } else if timing != nil {
            retry[disk.registryID] = disk
        }
        guard success, let timing else { return nil }
        return EjectionTiming.valid(now - timing.start)
    }
    func toolTip(for disk: ExternalDisk) -> String {
        if ejecting[disk.registryID] != nil {
            return "Идёт безопасное извлечение. Не отключайте кабель, пока операция не завершится."
        }
        return "Безопасно извлечь накопитель «\(disk.name)»."
    }
    func title(for disk: ExternalDisk, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String {
        let suffix = rows.filter { $0.name == disk.name }.count > 1 ? " (\(disk.identifier))" : ""
        if let timing = timings[disk.registryID] {
            let countdown = EjectionTiming.countdown(start: timing.start, estimate: timing.estimate, now: now)
            return "Отключение \(disk.name)\(suffix) (\(countdown))"
        }
        return "Отключить диск \(disk.name)\(suffix)"
    }
}

enum ExternalDisks {
    typealias Record = [String: Any]
    struct Failure: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }
    struct Holder: Sendable {
        let pid: Int32
        let name: String
    }
    struct EjectionResult: Sendable {
        let success: Bool
        let details: String
        let blockerPID: Int32?
        let blockerName: String?
        var holders: [Holder] = []
    }
    static func wholeNumber(_ id: String) -> Int? {
        guard id.hasPrefix("disk"), !id.dropFirst(4).isEmpty,
              id.dropFirst(4).allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Int(id.dropFirst(4)), n >= 0 else { return nil }
        return n
    }
    static func parent(_ id: String) -> String? {
        guard id.hasPrefix("disk") else { return nil }
        let number = id.dropFirst(4).prefix { $0.isASCII && $0.isNumber }
        guard !number.isEmpty else { return nil }
        return "disk" + number
    }

    private static func command(_ executable: String, _ arguments: [String]) throws -> (Int32, Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        // PID/command parsing is intentionally independent of the UI language.
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"; env["LANG"] = "C"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }
    private static func plist(_ args: [String]) throws -> Record {
        let (status, data) = try command("/usr/sbin/diskutil", args)
        guard status == 0,
              let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? Record else {
            throw Failure(message: "Не удалось получить список дисков macOS.")
        }
        return value
    }
    private static func records(_ plist: Record) -> [Record] {
        plist["AllDisksAndPartitions"] as? [Record] ?? []
    }
    private static func identity(_ id: String) -> UInt64? {
        let media = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, id))
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var registry: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &registry) == KERN_SUCCESS, registry != 0 else { return nil }
        return registry
    }

    // One entry per external physical device, not one per partition or APFS volume.
    // The full disk list is needed to map synthesized APFS containers to physical stores.
    static func parse(external: [Record], all: [Record],
                      media: (String) -> (UInt64, String)?) -> [ExternalDisk] {
        external.compactMap { disk -> ExternalDisk? in
            guard let id = disk["DeviceIdentifier"] as? String, wholeNumber(id) != nil,
                  let (key, fallback) = media(id) else { return nil }
            let partitions = disk["Partitions"] as? [Record] ?? []
            let apfs = all.filter { container in
                let stores = container["APFSPhysicalStores"] as? [Record] ?? []
                return !stores.isEmpty && stores.allSatisfy {
                    ($0["DeviceIdentifier"] as? String).flatMap(parent) == id
                }
            }.flatMap { $0["APFSVolumes"] as? [Record] ?? [] }
            let volumes = [disk] + partitions + apfs
            var names: [String] = []
            var mountPoints: [String] = []
            for v in volumes {
                guard let mount = v["MountPoint"] as? String, mount.hasPrefix("/Volumes/"),
                      let name = v["VolumeName"] as? String, !name.isEmpty else { continue }
                if !names.contains(name) { names.append(name) }
                if !mountPoints.contains(mount) { mountPoints.append(mount) }
            }
            if names.isEmpty {
                // A connected but unmounted drive still needs an eject option.
                for v in [disk] + partitions {
                    guard (v["Content"] as? String) != "EFI",
                          let name = v["VolumeName"] as? String, !name.isEmpty else { continue }
                    if !names.contains(name) { names.append(name) }
                }
            }
            return ExternalDisk(identifier: id, registryID: key,
                name: names.isEmpty ? (fallback.isEmpty ? id : fallback) : names.joined(separator: " / "), mountPoints: mountPoints)
        }.sorted { $0.number < $1.number }
    }

    static func connected() throws -> [ExternalDisk] {
        let external = records(try plist(["list", "-plist", "external", "physical"]))
        guard !external.isEmpty else { return [] }
        let all = records(try plist(["list", "-plist"]))
        return parse(external: external, all: all) { id in
            guard let key = identity(id),
                  let info = try? plist(["info", "-plist", id]),
                  info["Internal"] as? Bool == false,
                  info["WholeDisk"] as? Bool == true,
                  info["VirtualOrPhysical"] as? String == "Physical",
                  identity(id) == key else { return nil }
            return (key, info["MediaName"] as? String ?? id)
        }
    }

    static func blocker(_ output: String) -> (Int32?, String?) {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)(?:dissented by|blocked by|in use by)\s+(?:process\s+)?PID\s+(\d+)(?:\s*\(([^)\r\n]+)\))?"#),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let pidRange = Range(match.range(at: 1), in: output),
              let pid = Int32(output[pidRange]), pid > 0 else { return (nil, nil) }
        let name = Range(match.range(at: 2), in: output).map { String(output[$0]) }
        return (pid, name)
    }
    // lsof field mode gives only PID/command, not filenames or file contents.
    static func parseHolders(_ output: String) -> [Holder] {
        var result: [Holder] = []
        var pid: Int32?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.first == "p" { pid = Int32(line.dropFirst()) }
            else if line.first == "c", let pid, pid > 0, line.count > 1 {
                result.append(Holder(pid: pid, name: String(line.dropFirst())))
            }
        }
        return result
    }
    private static func holders(on disk: ExternalDisk) -> [Holder] {
        guard let current = try? connected().first(where: {
            $0.identifier == disk.identifier && $0.registryID == disk.registryID
        }) else { return [] }
        var found: [Int32: Holder] = [:]
        for mount in current.mountPoints {
            guard identity(disk.identifier) == disk.registryID,
                  let (_, data) = try? command("/usr/sbin/lsof", ["-nP", "+c", "0", "-Fpc", "+f", "--", mount]) else { continue }
            for holder in parseHolders(String(decoding: data, as: UTF8.self)) {
                found[holder.pid] = holder
            }
        }
        return found.values.sorted { $0.pid < $1.pid }
    }
    private static func failure(from data: Data, disk: ExternalDisk) -> EjectionResult {
        let details = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let (pid, reportedName) = blocker(details)
        var name = reportedName
        if name == nil, let pid, let (status, data) = try? command("/bin/ps", ["-p", String(pid), "-o", "comm="]), status == 0 {
            let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { name = value }
        }
        return .init(success: false, details: details, blockerPID: pid, blockerName: name,
                     holders: name == nil ? holders(on: disk) : [])
    }
    static func eject(_ disk: ExternalDisk) -> EjectionResult {
        do {
            // BSD identifiers can be reused after unplugging. Revalidate physical status
            // and IORegistry identity immediately before passing only this whole device.
            guard try connected().contains(where: { $0.identifier == disk.identifier && $0.registryID == disk.registryID }),
                  identity(disk.identifier) == disk.registryID else {
                return .init(success: false, details: "Диск уже отключён или заменён. Обновите меню.", blockerPID: nil, blockerName: nil)
            }
            let device = "/dev/\(disk.identifier)"
            // The non-forced whole-disk unmount gives Disk Arbitration a chance
            // to report a dissenter PID. Never proceed to eject on a refusal.
            let (unmountStatus, unmountData) = try command("/usr/sbin/diskutil", ["unmountDisk", device])
            if unmountStatus != 0 { return failure(from: unmountData, disk: disk) }
            guard identity(disk.identifier) == disk.registryID else {
                return .init(success: false, details: "Диск уже отключён или заменён.", blockerPID: nil, blockerName: nil)
            }
            let (status, data) = try command("/usr/sbin/diskutil", ["eject", device])
            if status != 0 { return failure(from: data, disk: disk) }
            return .init(success: true, details: String(decoding: data, as: UTF8.self), blockerPID: nil, blockerName: nil)
        } catch {
            return .init(success: false, details: error.localizedDescription, blockerPID: nil, blockerName: nil)
        }
    }
}
