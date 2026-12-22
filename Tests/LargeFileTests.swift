import Darwin
import Foundation

@main
struct LargeFileTests {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("ShowFreeSpaceTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            if ProcessInfo.processInfo.environment["SHOWFREESPACE_KEEP_TEST_FILES"] != "1" {
                try? fm.removeItem(at: root)
            }
        }
        func add(_ path: String, _ size: Int) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var gen = SystemRandomNumberGenerator()
            let data = Data((0..<size).map { _ in UInt8.random(in: .min ... .max, using: &gen) })
            try data.write(to: url)
        }
        try add("large.bin", 65_536)
        try add("nested/medium.bin", 16_384)
        try add("tiny.bin", 16)
        try add(".hidden/no.bin", 131_072)
        try add("DropBox/no.bin", 131_072)
        try add("sandbox/.stfolder/readme", 10)
        try add("sandbox/no.bin", 131_072)
        try add("Test.vmwarevm/no.bin", 131_072)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.bin"),
                                  withDestinationURL: root.appendingPathComponent("large.bin"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("nested-link"),
                                  withDestinationURL: root.appendingPathComponent("nested"))
        let flags = try root.resourceValues(forKeys: [.isUbiquitousItemKey])
        if flags.isUbiquitousItem == true {
            do {
                _ = try LargeFileScanner.checkedRoot(root)
                preconditionFailure("Accepted an iCloud folder in production policy")
            } catch { }
        }
        let scan = try LargeFileScanner.scan(root, minimumBytes: 8192, policy: .fixture)
        precondition(scan.matches == 2, "unexpected matches: \(scan.files.map { $0.url.lastPathComponent })")
        precondition(scan.files.map { $0.url.lastPathComponent } == ["large.bin", "medium.bin"])
        let limited = try LargeFileScanner.scan(root, minimumBytes: 8192, limit: 1, policy: .fixture)
        precondition(limited.matches == 2 && limited.files.count == 1)
        try LargeFileScanner.checkForTrash(scan.files[0], in: scan.root, policy: .fixture)
        try LargeFileScanner.checkForTrash(scan.files[1], in: scan.root, policy: .fixture)
        try add("large.bin", 32768)
        do {
            try LargeFileScanner.checkForTrash(scan.files[0], in: scan.root, policy: .fixture)
            preconditionFailure("Accepted changed file")
        } catch { }
        let next = try LargeFileScanner.scan(root, minimumBytes: 8192, policy: .fixture)
        let victim = next.files.first { $0.url.lastPathComponent == "medium.bin" }!
        let moved = root.appendingPathComponent("original-temp")
        try fm.moveItem(at: root.appendingPathComponent("nested"), to: moved)
        try fm.createSymbolicLink(at: root.appendingPathComponent("nested"), withDestinationURL: moved)
        do {
            try LargeFileScanner.checkForTrash(victim, in: root, policy: .fixture)
            preconditionFailure("Accepted symlink replacement")
        } catch { }
        let another = root.appendingPathComponent("another", isDirectory: true)
        try add("another/track.m4a", 16_384)
        try add(".ollama/models/blobs/sha256-example", 24_576)
        try add("weights.safetensors", 20_480)
        try add("Shows/clip.mov", 28_672)
        let inv = try LargeFileScanner.inventory(roots: [root, root], minimumBytes: 8192, policy: .fixture)
        precondition(inv.folders == 1)
        precondition(inv.files.contains { $0.url.lastPathComponent == "track.m4a" && $0.kind == .audio })
        precondition(inv.files.contains { $0.url.lastPathComponent == "clip.mov" && $0.kind == .video })
        precondition(inv.files.contains { $0.url.lastPathComponent == "sha256-example" && $0.kind == .ollama })
        precondition(inv.files.contains { $0.url.lastPathComponent == "weights.safetensors" && $0.kind == .model })
        precondition(FileKind.guess(another.appendingPathComponent("qwen.safetensors")) == .llm)
        precondition(FileKind.guess(another.appendingPathComponent("model.GGUF")) == .llm)
        precondition(FileKind.guess(another.appendingPathComponent("file.bin")) == .other)
        precondition(!inv.files.contains { $0.url.path.contains("Test.vmwarevm/") || $0.url.lastPathComponent == "link.bin" })
        print("OK: сортировка, порог, лимит, исключения распознавание типов и повторная проверка перед Корзиной")
    }
}
