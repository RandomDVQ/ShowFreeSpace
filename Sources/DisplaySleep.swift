import AppKit
import CoreGraphics
import IOKit.pwr_mgt

enum DisplaySleepError: LocalizedError {
    case assertion(Int32)
    case command(Int32)

    var errorDescription: String? {
        switch self {
        case .assertion(let status): return "macOS не разрешила удерживать компьютер активным (\(status))."
        case .command(let status): return "macOS не погасила экран (код \(status))."
        }
    }
}

final class DisplaySleepAssertion {
    let identifier: IOPMAssertionID

    init() throws {
        var id: IOPMAssertionID = 0
        let code = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "ShowFreeSpace: экран выключен, Mac работает" as CFString, &id
        )
        guard code == kIOReturnSuccess else { throw DisplaySleepError.assertion(code) }
        identifier = id
    }

    deinit { IOPMAssertionRelease(identifier) }
}

struct DisplaySleepSession {
    enum Phase { case waiting, dark, finished }
    private(set) var phase: Phase = .waiting

    mutating func slept() { if phase == .waiting { phase = .dark } }
    mutating func woke() { if phase == .dark { phase = .finished } }
    mutating func timedOut(isDark: Bool) {
        if phase == .waiting { phase = isDark ? .dark : .finished }
    }
}

enum IdleDisplayDelay: Int, CaseIterable {
    case disabled = 0, ten = 10, twenty = 20, thirty = 30, sixty = 60, twoHours = 120

    var title: String { self == .disabled ? "Отключено" : self == .twoHours ? "2 часа" : "\(rawValue) мин" }
    var seconds: TimeInterval { Double(rawValue) * 60 }
    static let defaultsKey = "idleDisplaySleepMinutes"
    static func saved(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.integer(forKey: defaultsKey)) ?? .disabled
    }
}

// Do not treat arbitrary power assertions (downloads, background tasks or even
// an old browser Video Wake Lock) as evidence that a person is watching video.
struct VideoWakeRequest: Hashable {
    let pid: pid_t
    let identifier: UInt64
}

struct ForegroundVideoGuard {
    private var previousRequests: Set<VideoWakeRequest>?
    private var eligible: Set<VideoWakeRequest> = []
    private var previousFront: pid_t?
    private var previousInputTime: TimeInterval?

    mutating func reset() { self = Self() }

    // Only a newly observed, video-specific display request in the foreground
    // near an actual input can protect the screen. A new input may mean a
    // tab/window switch; drop protection until a new request is observed.
    // Unknown or already-existing requests deliberately never suppress sleep.
    mutating func update(front: pid_t?, requests: Set<VideoWakeRequest>?,
                         idle: TimeInterval?, uptime: TimeInterval) -> Bool {
        guard let requests, let idle, idle.isFinite, idle >= 0,
              uptime.isFinite, uptime >= 0 else { reset(); return false }
        let inputTime = uptime - idle
        let changedInput = previousInputTime.map { inputTime > $0 + 0.5 } ?? false
        if changedInput || foregroundChanged(front) { eligible.removeAll() }
        eligible.formIntersection(requests)
        if let prior = previousRequests, let front, idle <= 15 {
            eligible.formUnion(requests.subtracting(prior).filter { $0.pid == front })
        }
        previousRequests = requests
        previousFront = front
        previousInputTime = inputTime
        guard let front else { return false }
        return eligible.contains { $0.pid == front }
    }

    private func foregroundChanged(_ front: pid_t?) -> Bool { previousFront != front }
}

enum VideoPlaybackSystem {
    // Match only the exact video signals measured for Chromium and VLC.
    // UserIsActive and PreventUserIdleSystemSleep are not display requests.
    static func isVideoDisplayRequest(type: String, name: String, bundle: String) -> Bool {
        guard type == "NoDisplaySleepAssertion" || type == "PreventUserIdleDisplaySleep" else { return false }
        if bundle == "org.videolan.vlc" { return name == "VLC media playback" }
        let chromium: Set<String> = ["com.google.Chrome", "com.google.Chrome.beta",
            "com.google.Chrome.canary", "org.chromium.Chromium", "com.microsoft.edgemac",
            "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"]
        return chromium.contains(bundle) && name == "Video Wake Lock"
    }

    static func videoRequests() -> Set<VideoWakeRequest>? {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let values = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        var result: Set<VideoWakeRequest> = []
        for (number, assertions) in values {
            let pid = number.int32Value
            guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }
            for a in assertions {
                guard let level = a["AssertLevel"] as? NSNumber, level.intValue > 0,
                      let type = a["AssertType"] as? String,
                      let name = a["AssertName"] as? String,
                      isVideoDisplayRequest(type: type, name: name, bundle: bundle),
                      let identifier = (a["GlobalUniqueID"] ?? a["AssertionId"]) as? NSNumber else { continue }
                result.insert(VideoWakeRequest(pid: pid, identifier: identifier.uint64Value))
            }
        }
        return result
    }
}

// One attempt per idle period; avoid repeatedly blanking the screen after wake
// or looping when a system command fails. A new keyboard/mouse event rearms it.
struct IdleDisplayPolicy {
    private var attempted = false
    private var previousIdle: TimeInterval?
    private var lastProtectedIdle: TimeInterval = 0
    mutating func reset() { attempted = false; previousIdle = nil; lastProtectedIdle = 0 }

    mutating func shouldSleep(delay: IdleDisplayDelay, idle: TimeInterval?,
                              allDisplaysAsleep: Bool?, sessionActive: Bool,
                              visibleVideoPlaying: Bool = false) -> Bool {
        guard delay != .disabled else { reset(); return false }
        guard let idle, idle.isFinite, idle >= 0 else { return false }
        if let previousIdle, idle < previousIdle { attempted = false; lastProtectedIdle = 0 }
        previousIdle = idle
        if visibleVideoPlaying {
            lastProtectedIdle = idle
            attempted = false
            return false
        }
        guard idle - lastProtectedIdle >= delay.seconds else { attempted = false; return false }
        guard !attempted, let allDisplaysAsleep else { return false }
        attempted = true
        return !allDisplaysAsleep && !sessionActive
    }
}

enum IdleDisplaySystem {
    static func idleSeconds() -> TimeInterval? {
        // HID system state covers real keyboard and pointing-device input.
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return nil }
        let seconds = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    static func allDisplaysAsleep() -> Bool? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success, count > 0 else { return nil }
        return displays.prefix(Int(count)).allSatisfy { CGDisplayIsAsleep($0) != 0 }
    }
}

@MainActor
final class DisplaySleepController {
    private var assertion: DisplaySleepAssertion?
    var isActive: Bool { assertion != nil }
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Task<Void, Never>?
    private var session = DisplaySleepSession()
    private var operation = UUID()

    func activate(onError: @escaping @MainActor (Error) -> Void) throws {
        guard assertion == nil else { return }
        assertion = try DisplaySleepAssertion()
        session = DisplaySleepSession()
        let id = UUID()
        operation = id
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                             object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.session.slept()
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                             object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.session.woke()
                if self.session.phase == .finished { self.stop() }
            }
        })

        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        command.arguments = ["displaysleepnow"]
        command.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            guard status != 0 else { return }
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.stop()
                onError(DisplaySleepError.command(status))
            }
        }
        do { try command.run() }
        catch { stop(); throw error }

        watchdog = Task { @MainActor [weak self] in
            // Have a fallback if notifications are missing, for example after an immediate wake.
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 4_000_000_000) }
                catch { return }
                guard let self, self.operation == id else { return }
                let dark = CGDisplayIsAsleep(CGMainDisplayID()) != 0
                if self.session.phase == .waiting {
                    self.session.timedOut(isDark: dark)
                } else if !dark {
                    self.session.woke()
                }
                if self.session.phase == .finished { self.stop(); return }
            }
        }
    }

    func stop() {
        operation = UUID()
        watchdog?.cancel()
        watchdog = nil
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
        assertion = nil
    }
}
