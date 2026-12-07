import Foundation

public struct ReleaseUpdate: Equatable, Sendable {
    public let version: String
    public let url: URL
    public let brewCommand: String

    public init(version: String, url: URL, brewCommand: String = "brew update && brew upgrade --cask quotabar") {
        self.version = version
        self.url = url
        self.brewCommand = brewCommand
    }
}

public enum UpdateCheckerError: Error, Equatable, Sendable {
    case invalidResponse
    case httpError(Int)
}

public enum UpdateChecker {
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/JaroMarko/QuotaBar/releases/latest")!
    public static let checkInterval: TimeInterval = 24 * 60 * 60

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let draft: Bool?
        let prerelease: Bool?
    }

    public static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        guard let lhs = parseVersion(candidate), let rhs = parseVersion(current) else { return false }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    public static func parseRelease(_ data: Data, currentVersion: String) throws -> ReleaseUpdate? {
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            throw UpdateCheckerError.invalidResponse
        }
        if release.draft == true || release.prerelease == true { return nil }
        let normalized = normalizeVersion(release.tag_name)
        guard parseVersion(normalized) != nil else { throw UpdateCheckerError.invalidResponse }
        guard isVersion(normalized, newerThan: currentVersion) else { return nil }
        guard let url = URL(string: release.html_url),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              url.path.hasPrefix("/JaroMarko/QuotaBar/") else {
            throw UpdateCheckerError.invalidResponse
        }
        return ReleaseUpdate(version: normalized, url: url)
    }

    public static func checkLatest(currentVersion: String, session: URLSession = .shared) async throws -> ReleaseUpdate? {
        guard parseVersion(currentVersion) != nil else { return nil }
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("QuotaBar/\(normalizeVersion(currentVersion))", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateCheckerError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw UpdateCheckerError.httpError(http.statusCode) }
        return try parseRelease(data, currentVersion: currentVersion)
    }

    private static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private static func parseVersion(_ raw: String) -> [Int]? {
        let normalized = normalizeVersion(raw)
        guard !normalized.isEmpty else { return nil }
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        numbers.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let value = Int(part) else { return nil }
            numbers.append(value)
        }
        return numbers.isEmpty ? nil : numbers
    }
}
