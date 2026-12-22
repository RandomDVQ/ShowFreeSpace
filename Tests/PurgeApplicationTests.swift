import AppKit

@main
struct PurgeApplicationTests {
    @MainActor static func main() {
        let missing = URL(fileURLWithPath: "/Applications/ShowFreeSpace-Purge-absent-\(UUID().uuidString).app")
        precondition(PurgeApplication.validatedURL(nil) == nil)
        precondition(PurgeApplication.validatedURL(missing) == nil)
        let own = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Release/ShowFreeSpace.app")
        precondition(PurgeApplication.validatedURL(own) == nil)
        let entry = NSMenuItem(title: "Запустить Purge", action: nil, keyEquivalent: "")
        PurgeApplication.updateMenuItem(entry, installed: nil)
        precondition(!entry.isEnabled && entry.toolTip == "Purge не установлен")
        if let installed = PurgeApplication.installedURL() {
            precondition(PurgeApplication.validatedURL(installed) != nil)
            PurgeApplication.updateMenuItem(entry, installed: installed)
            precondition(entry.isEnabled && entry.toolTip == "Открыть Purge для очистки диска.")
            print("OK: Purge installed at \(installed.path); menu enabled")
        } else {
            print("OK: Purge absent; menu disabled")
        }
        PurgeApplication.updateMenuItem(entry, installed: nil)
        precondition(!entry.isEnabled)
        print("OK: missing/stale/wrong bundle rejected, menu rechecks installation")
    }
}
