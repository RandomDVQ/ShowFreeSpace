import Foundation

@main
struct DisplaySleepTests {
    static func main() throws {
        var session = DisplaySleepSession()
        session.woke()
        precondition(session.phase == .waiting)
        session.slept()
        precondition(session.phase == .dark)
        session.woke()
        precondition(session.phase == .finished)

        session = DisplaySleepSession()
        session.timedOut(isDark: false)
        precondition(session.phase == .finished)
        session = DisplaySleepSession()
        session.timedOut(isDark: true)
        precondition(session.phase == .dark)
        session.woke()
        precondition(session.phase == .finished)

        let assertion = try DisplaySleepAssertion()
        precondition(assertion.identifier != 0)
        withExtendedLifetime(assertion) {}
        print("OK: display session and system idle-sleep assertion")
    }
}
