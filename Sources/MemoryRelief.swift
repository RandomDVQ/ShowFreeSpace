import Foundation

// Only the documented macOS disk-buffer cache purge. Never allocate artificial
// memory pressure, signal apps, force swap, delete files or change sudo policy.
enum MemoryRelief {
    struct ResultInfo {
        let status: Int32
        let message: String
    }
    enum Outcome: Equatable { case completed, cancelled }
    struct CommandError: LocalizedError {
        let details: String
        var errorDescription: String? { details }
    }
    static let directPath = "/usr/sbin/purge"
    static let authorizationPath = "/usr/bin/osascript"
    static let authorizationArguments = ["-e", "do shell script \"/usr/sbin/purge\" with administrator privileges"]

    static func run(execute: (String, [String]) throws -> ResultInfo = executeCommand) throws -> Outcome {
        let direct = try execute(directPath, [])
        if direct.status == 0 { return .completed }
        // On current macOS purge requires root. Let the OS show its normal
        // authorization dialog, only after the user deliberately clicked the menu.
        let lower = direct.message.lowercased()
        guard lower.contains("operation not permitted") || lower.contains("permission denied") else {
            throw CommandError(details: direct.message.isEmpty ? "Код ошибки: \(direct.status)" : direct.message)
        }
        let authorized = try execute(authorizationPath, authorizationArguments)
        if authorized.status == 0 { return .completed }
        if authorized.message.contains("(-128)") { return .cancelled }
        throw CommandError(details: authorized.message.isEmpty ? "Код ошибки: \(authorized.status)" : authorized.message)
    }

    static func executeCommand(_ executable: String, _ arguments: [String]) throws -> ResultInfo {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ResultInfo(status: process.terminationStatus,
                          message: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
