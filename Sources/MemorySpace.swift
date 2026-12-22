import AppKit
import Darwin
import Foundation

struct MemorySpace {
    static func freeBytes(freePages: UInt64, speculativePages: UInt64, pageSize: UInt64) -> UInt64 {
        // Mach's free_count includes speculative cache pages; vm_stat reports them separately.
        (freePages - min(freePages, speculativePages)) * pageSize
    }

    struct Reading {
        let free: UInt64
        let available: UInt64
    }

    static func estimate(freePages: UInt64, speculativePages: UInt64, fileBackedPages: UInt64,
                         pageSize: UInt64, physicalBytes: UInt64) -> Reading {
        let free = freeBytes(freePages: freePages, speculativePages: speculativePages, pageSize: pageSize)
        // Pageable file-backed pages are a proxy for reclaimable cache. This is
        // an estimate, not the amount any particular application can allocate.
        let cache = fileBackedPages * pageSize
        return Reading(free: free, available: min(physicalBytes, free + cache))
    }

    static func read() throws -> Reading {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64_data_t()
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        let capacity = MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw CocoaError(.fileReadUnknown) }
        return estimate(freePages: UInt64(stats.free_count),
                        speculativePages: UInt64(stats.speculative_count),
                        fileBackedPages: UInt64(stats.external_page_count),
                        pageSize: UInt64(pageSize),
                        physicalBytes: ProcessInfo.processInfo.physicalMemory)
    }
}

enum MemoryPressure: Int32 {
    case normal = 1, warning = 2, critical = 4

    static func current() -> Self? {
        var value: Int32 = 0
        var size = MemoryLayout.size(ofValue: value)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size else { return nil }
        return Self(rawValue: value)
    }

    var color: NSColor {
        switch self {
        case .normal: return .systemGreen
        case .warning: return .systemYellow
        case .critical: return .systemRed
        }
    }

    var label: String {
        switch self {
        case .normal: return "нормальная"
        case .warning: return "повышенная"
        case .critical: return "критическая"
        }
    }
}

enum DiskPressure {
    case normal, warning, critical

    static func diskIcon(for pressure: Self?) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil) else { return nil }
        if let pressure,
           let colored = symbol.withSymbolConfiguration(.init(paletteColors: [pressure.color])) {
            colored.isTemplate = false
            return colored
        }
        symbol.isTemplate = true
        return symbol
    }

    static func from(available: UInt64, capacity: UInt64?) -> Self? {
        guard let capacity, capacity > 0 else { return nil }
        if available > capacity / 10 { return .normal }
        if available > capacity / 20 { return .warning }
        return .critical
    }

    var color: NSColor {
        switch self {
        case .normal: return .systemGreen
        case .warning: return .systemYellow
        case .critical: return .systemRed
        }
    }
}

struct StatusReading {
    let diskBytes: UInt64?
    let memory: MemorySpace.Reading?
    let diskCapacity: UInt64?

    init(diskBytes: UInt64?, memory: MemorySpace.Reading?, diskCapacity: UInt64? = nil) {
        self.diskBytes = diskBytes
        self.memory = memory
        self.diskCapacity = diskCapacity
    }

    var diskPressure: DiskPressure? {
        diskBytes.flatMap { DiskPressure.from(available: $0, capacity: diskCapacity) }
    }

    private var disk: String { diskBytes.map { DiskSpace.menuTitle($0) } ?? "— ГБ" }
    private var available: String { memory.map { DiskSpace.menuTitle($0.available) } ?? "— ГБ" }
    private var physicallyFree: String { memory.map { DiskSpace.menuTitle($0.free) } ?? "— ГБ" }
    var title: String { "\(disk) / \(available)" }
    var details: String { "Диск: \(disk) · Доступная ОЗУ: \(available) · Физически свободно: \(physicallyFree)" }

    func attributedTitle(pressure: MemoryPressure?, font: NSFont, showUnits: Bool = true) -> NSAttributedString {
        func display(_ bytes: UInt64?) -> String {
            bytes.map { DiskSpace.menuTitle($0, showUnits: showUnits) } ?? (showUnits ? "— ГБ" : "—")
        }
        func segment(_ text: String, _ color: NSColor? = nil) -> NSAttributedString {
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if let color { attributes[.foregroundColor] = color }
            return NSAttributedString(string: text, attributes: attributes)
        }
        let result = NSMutableAttributedString(attributedString: segment(display(diskBytes), diskPressure?.color))
        result.append(segment(" / "))
        result.append(segment(display(memory?.available), memory == nil ? nil : pressure?.color))
        return result
    }

    static func current() -> Self {
        let disk = try? DiskSpace.read()
        return Self(diskBytes: disk?.available, memory: try? MemorySpace.read(), diskCapacity: disk?.capacity)
    }
}
