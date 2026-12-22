import Foundation

struct ReleaseVersion: Comparable, CustomStringConvertible {
    let parts: [Int]
    init?(_ value: String) {
        let v = value.hasPrefix("v") || value.hasPrefix("V") ? String(value.dropFirst()) : value
        let components = v.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3,
              components.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              components.allSatisfy({ Int($0) != nil }) else { return nil }
        parts = components.compactMap { Int($0) }
    }
    var description: String { parts.map(String.init).joined(separator: ".") }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let html_url: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
}

struct GitHubUpdate {
    let version: ReleaseVersion
    let download: URL
    let releasePage: URL
}

enum UpdateError: LocalizedError {
    case repositoryNotConfigured, invalidResponse, http(Int), noRelease
    var errorDescription: String? {
        switch self {
        case .repositoryNotConfigured: return "Репозиторий обновлений не настроен."
        case .invalidResponse: return "GitHub вернул некорректные данные релиза."
        case .http(let code): return "GitHub вернул ошибку HTTP \(code)."
        case .noRelease: return "Опубликованного релиза пока нет."
        }
    }
}

enum UpdateChecker {
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
    static var repository: String? {
        Bundle.main.object(forInfoDictionaryKey: "ShowFreeSpaceGitHubRepository") as? String
    }
    static func validRepository(_ repo: String) -> Bool {
        let pieces = repo.split(separator: "/", omittingEmptySubsequences: false)
        return pieces.count == 2 && pieces.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." &&
            $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        }
    }
    static func githubURL(_ text: String, matchingPath path: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https",
              url.host?.lowercased() == "github.com", url.user == nil,
              url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.path == path else { return nil }
        return url
    }
    static func evaluate(_ release: GitHubRelease, current: String, repository: String) throws -> GitHubUpdate? {
        guard validRepository(repository), let installed = ReleaseVersion(current),
              !release.draft, !release.prerelease,
              let version = ReleaseVersion(release.tag_name),
              let page = githubURL(release.html_url, matchingPath: "/\(repository)/releases/tag/\(release.tag_name)") else {
            throw UpdateError.invalidResponse
        }
        guard version > installed else { return nil }
        let wanted = ["ShowFreeSpace-\(version)-macOS-universal.dmg",
                      "ShowFreeSpace-\(version)-macOS-universal.zip"]
        for filename in wanted {
            if let asset = release.assets.first(where: { $0.name == filename }),
               let download = githubURL(asset.browser_download_url,
                                        matchingPath: "/\(repository)/releases/download/\(release.tag_name)/\(filename)") {
                return .init(version: version, download: download, releasePage: page)
            }
        }
        // The release page is a safe fallback, never an arbitrary asset URL.
        return .init(version: version, download: page, releasePage: page)
    }

    static func latest(repository: String, current: String) async throws -> GitHubUpdate? {
        guard validRepository(repository),
              let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw UpdateError.repositoryNotConfigured
        }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ShowFreeSpace/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse,
              response.url?.scheme == "https", response.url?.host?.lowercased() == "api.github.com" else {
            throw UpdateError.invalidResponse
        }
        if response.statusCode == 404 { throw UpdateError.noRelease }
        guard response.statusCode == 200 else { throw UpdateError.http(response.statusCode) }
        return try evaluate(JSONDecoder().decode(GitHubRelease.self, from: data),
                            current: current, repository: repository)
    }
}
