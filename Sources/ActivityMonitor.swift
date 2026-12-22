import AppKit

@MainActor
enum ActivityMonitor {
    private static let bundleID = "com.apple.ActivityMonitor"

    static func restart() async throws -> (old: [pid_t], new: pid_t) {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            throw Failure.notFound
        }
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated }
        let previous = existing.map(\.processIdentifier)
        for app in existing { _ = app.terminate() }
        if !(await waitForExit(existing, checks: 15)) {
            for app in existing where !app.isTerminated { _ = app.forceTerminate() }
            guard await waitForExit(existing, checks: 50) else { throw Failure.didNotExit }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let app = try await workspace.openApplication(at: url, configuration: configuration)
        _ = app.activate(options: [.activateAllWindows])
        return (previous, app.processIdentifier)
    }

    private static func waitForExit(_ apps: [NSRunningApplication], checks: Int) async -> Bool {
        for _ in 0..<checks {
            if apps.allSatisfy(\.isTerminated) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return apps.allSatisfy(\.isTerminated)
    }

    private enum Failure: LocalizedError {
        case notFound, didNotExit
        var errorDescription: String? {
            switch self {
            case .notFound: return "macOS не нашла приложение «Мониторинг системы»."
            case .didNotExit: return "Старый экземпляр «Мониторинга системы» не завершился."
            }
        }
    }
}
