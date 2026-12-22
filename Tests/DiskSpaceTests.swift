import AppKit

@main
struct DiskSpaceTests {
    static func main() throws {
        for (input, expected): (UInt64, String) in [
            (0, "0,00 ГБ"), (1_000_000_000, "1,00 ГБ"),
            (53_925_232_190, "53,93 ГБ"), (54_020_000_000, "54,02 ГБ"),
            (54_024_999_999, "54,02 ГБ"), (54_025_000_000, "54,03 ГБ")
        ] {
            precondition(DiskSpace.menuTitle(input) == expected, "\(input): \(DiskSpace.menuTitle(input))")
        }
        precondition(MemorySpace.freeBytes(freePages: 12, speculativePages: 3, pageSize: 16384) == 147456)
        precondition(MemorySpace.freeBytes(freePages: 2, speculativePages: 3, pageSize: 16384) == 0)
        let estimate = MemorySpace.estimate(freePages: 12, speculativePages: 3, fileBackedPages: 20,
                                            pageSize: 16384, physicalBytes: 1_000_000)
        precondition(estimate.free == 147456 && estimate.available == 475136)
        let capped = MemorySpace.estimate(freePages: 12, speculativePages: 3, fileBackedPages: 20,
                                          pageSize: 16384, physicalBytes: 200_000)
        precondition(capped.available == 200_000)
        let memory = MemorySpace.Reading(free: 400_000_000, available: 5_200_000_000)
        let reading = StatusReading(diskBytes: 54_020_000_000, memory: memory, diskCapacity: 500_000_000_000)
        precondition(reading.title == "54,02 ГБ / 5,20 ГБ")
        precondition(reading.details.contains("Физически свободно: 0,40 ГБ"))
        precondition(StatusReading(diskBytes: nil, memory: memory).title == "— ГБ / 5,20 ГБ")
        precondition(StatusReading(diskBytes: 54_020_000_000, memory: nil).title == "54,02 ГБ / — ГБ")
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        for (raw, color): (Int32, NSColor) in [(1, .systemGreen), (2, .systemYellow), (4, .systemRed)] {
            let pressure = MemoryPressure(rawValue: raw)
            precondition(pressure != nil)
            let title = reading.attributedTitle(pressure: pressure, font: font)
            precondition(title.string == reading.title)
            for showUnits in [true, false] {
                let formatted = reading.attributedTitle(pressure: pressure, font: font, showUnits: showUnits)
                let left = showUnits ? "54,02 ГБ" : "54,02"
                let right = showUnits ? "5,20 ГБ" : "5,20"
                precondition(formatted.string == "\(left) / \(right)")
                for index in 0..<formatted.length {
                    let actual = formatted.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
                    let expected: NSColor? = index < left.count ? .systemGreen : (index >= left.count + 3 ? color : nil)
                    precondition(actual == expected)
                }
            }
        }
        precondition(MemoryPressure(rawValue: 3) == nil)
        for (sample, pressure) in [(StatusReading(diskBytes: 54_020_000_000, memory: memory), nil as MemoryPressure?),
                                   (StatusReading(diskBytes: nil, memory: nil), .critical)] {
            let title = sample.attributedTitle(pressure: pressure, font: font)
            precondition(title.attribute(.foregroundColor, at: title.length - 1, effectiveRange: nil) == nil)
            title.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: title.length)) {
                value, _, _ in precondition(value == nil)
            }
        }
        for (available, expected, color): (UInt64, DiskPressure, NSColor) in [
            (101, .normal, .systemGreen), (100, .warning, .systemYellow),
            (51, .warning, .systemYellow), (50, .critical, .systemRed), (0, .critical, .systemRed)
        ] {
            let sample = StatusReading(diskBytes: available, memory: nil, diskCapacity: 1000)
            precondition(sample.diskPressure == expected)
            precondition(DiskPressure.diskIcon(for: sample.diskPressure)?.isTemplate == false)
            let formatted = sample.attributedTitle(pressure: .critical, font: font)
            precondition(formatted.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == color)
            precondition(formatted.attribute(.foregroundColor, at: formatted.length - 1, effectiveRange: nil) == nil)
        }
        precondition(DiskPressure.from(available: 0, capacity: 0) == nil)
        precondition(DiskPressure.diskIcon(for: nil)?.isTemplate == true)
        precondition(DiskPressure.from(available: 60, capacity: 601) == .warning)
        precondition(DiskPressure.from(available: 61, capacity: 601) == .normal)
        let ram = try MemorySpace.read()
        precondition(ram.free <= ram.available && ram.available <= ProcessInfo.processInfo.physicalMemory)
        let bytes = try DiskSpace.freeBytes()
        let url = URL(fileURLWithPath: DiskSpace.path, isDirectory: true)
        let total = try url.resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity
        precondition(total.map { bytes <= UInt64($0) } ?? false)
        print(bytes)
    }
}
