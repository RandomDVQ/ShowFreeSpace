import Foundation

struct DiskSpace {
    static let path = "/System/Volumes/Data"
    static let bytesPerGB: UInt64 = 1_000_000_000

    struct Reading {
        let available: UInt64
        let capacity: UInt64?
    }

    static func freeBytes() throws -> UInt64 { try read().available }

    static func read() throws -> Reading {
        // Use the system estimate with reclaimable space; raw free blocks omit it.
        // Recreate the URL to avoid using cached resource values between refreshes.
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let available = values.volumeAvailableCapacityForImportantUsage, available >= 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        let capacity = (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity
        return Reading(available: UInt64(available), capacity: capacity.flatMap { $0 > 0 ? UInt64($0) : nil })
    }

    static func menuTitle(_ bytes: UInt64, showUnits: Bool = true) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.roundingMode = .halfUp
        formatter.usesGroupingSeparator = false
        let amount = NSDecimalNumber(decimal: Decimal(bytes) / Decimal(bytesPerGB))
        let number = formatter.string(from: amount) ?? amount.stringValue
        return showUnits ? "\(number) ГБ" : number
    }
}
