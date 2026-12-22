import AppKit

enum PurgeApplication {
    static let bundleID = "io.getpurge.app"

    // A cached Launch Services registration can outlive an app that has been
    // moved or uninstalled. Require a real matching bundle and executable.
    static func validatedURL(_ url: URL?) -> URL? {
        guard let url, url.isFileURL,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID,
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return url
    }

    @MainActor static func installedURL() -> URL? {
        let workspace = NSWorkspace.shared
        if let url = validatedURL(workspace.urlForApplication(withBundleIdentifier: bundleID)) {
            return url
        }
        // A stale primary registration must not hide another installed copy.
        return workspace.urlsForApplications(withBundleIdentifier: bundleID).lazy
            .compactMap { validatedURL($0) }.first
    }

    @MainActor static func updateMenuItem(_ item: NSMenuItem, installed: URL?) {
        item.isEnabled = installed != nil
        item.toolTip = installed == nil ? "Purge не установлен" : "Открыть Purge для очистки диска."
    }
}
