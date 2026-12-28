import Foundation
@main struct MemoryReliefTests {
    static func main() throws {
        var calls: [String] = []
        let direct = try MemoryRelief.run { path, args in
            calls.append(path); precondition(args.isEmpty)
            return .init(status: 0, message: "")
        }
        precondition(direct == .completed && calls == [MemoryRelief.directPath])
        calls = []
        let authorized = try MemoryRelief.run { path, args in
            calls.append(path)
            if path == MemoryRelief.directPath { return .init(status: 1, message: "Operation not permitted") }
            precondition(args == MemoryRelief.authorizationArguments)
            return .init(status: 0, message: "")
        }
        precondition(authorized == .completed && calls == [MemoryRelief.directPath, MemoryRelief.authorizationPath])
        let cancelled = try MemoryRelief.run { path, _ in
            path == MemoryRelief.directPath ? .init(status: 1, message: "Permission denied")
                : .init(status: 1, message: "User canceled. (-128)")
        }
        precondition(cancelled == .cancelled)
        do {
            _ = try MemoryRelief.run { _, _ in .init(status: 2, message: "unexpected") }
            preconditionFailure("An unexpected error was ignored")
        } catch is MemoryRelief.CommandError {}
        print("OK: memory release direct, authorization, cancel and errors (mocked, no system cache changes)")
    }
}
