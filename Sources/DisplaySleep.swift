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

@MainActor
final class DisplaySleepController {
    private var assertion: DisplaySleepAssertion?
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
