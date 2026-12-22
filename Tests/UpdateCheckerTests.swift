import Foundation

@main
struct UpdateCheckerTests {
    static func main() async throws {
        let repo = "test-owner/ShowFreeSpace"
        let tag = "v1.2.15"
        let filename = "ShowFreeSpace-1.2.15-macOS-universal.dmg"
        let page = "https://github.com/\(repo)/releases/tag/\(tag)"
        let asset = "https://github.com/\(repo)/releases/download/\(tag)/\(filename)"
        let release = GitHubRelease(tag_name: tag, html_url: page, draft: false, prerelease: false,
            assets: [.init(name: filename, browser_download_url: asset)])
        precondition(ReleaseVersion("1.2.10")! > ReleaseVersion("1.2.9")!)
        precondition(ReleaseVersion("v1.2.15-beta") == nil)
        let update = try UpdateChecker.evaluate(release,current:"1.2.14",repository:repo)
        precondition(update?.version.description == "1.2.15" && update?.download.absoluteString == asset)
        let equal = try UpdateChecker.evaluate(release,current:"1.2.15",repository:repo)
        precondition(equal == nil)
        let newer = try UpdateChecker.evaluate(release,current:"1.3.0",repository:repo)
        precondition(newer == nil)
        let malicious = GitHubRelease(tag_name: tag, html_url: page, draft: false, prerelease: false,
            assets: [.init(name: filename,browser_download_url:"https://github.com.evil.example/\(filename)")])
        let fallback = try UpdateChecker.evaluate(malicious,current:"1.2.14",repository:repo)
        precondition(fallback?.download.absoluteString == page)
        precondition(!UpdateChecker.validRepository("test/../other"))
        let draft = GitHubRelease(tag_name: tag, html_url: page, draft: true, prerelease: false, assets: [])
        do { _ = try UpdateChecker.evaluate(draft,current:"1.2.14",repository:repo); preconditionFailure("Draft accepted") }
        catch UpdateError.invalidResponse {}
        if CommandLine.arguments.count == 3 {
            let actual = try await UpdateChecker.latest(repository: CommandLine.arguments[1],current: CommandLine.arguments[2])
            print(actual.map { "New release \($0.version): \($0.download)" } ?? "Latest release installed")
        }
        print("OK: version ordering, up-to-date, draft and invalid asset rejection")
    }
}
