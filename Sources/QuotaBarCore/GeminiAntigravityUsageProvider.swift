import Foundation
import CryptoKit

public struct GeminiAntigravityUsageProvider: UsageProvider {
    public let kind = ProviderKind.gemini
    public init() {}

    public func fetch() async throws -> UsageSnapshot {
        guard let cli = ExecutableLocator.find("agy") else { throw ProviderError.executableMissing("agy") }
        let result: ProcessResult
        do {
            result = try ProcessRunner.run(executable: cli, arguments: ["usage", "--json"], timeout: 20)
        } catch ProcessRunnerError.timedOut { throw ProviderError.timedOut("agy usage") }
        let stdout = String(decoding: result.stdout, as: UTF8.self)
        let stderr = String(decoding: result.stderr, as: UTF8.self)
        if result.exitCode != 0 {
            throw Self.classifyFailure(stdout: stdout, stderr: stderr)
        }
        return try Self.parse(stdout)
    }

    public static func parse(_ output: String, now: Date = Date()) throws -> UsageSnapshot {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first == "{" {
            return try parseJSON(trimmed, now: now)
        }
        return try parseLegacyTUI(output, now: now)
    }

    private struct UsageCLIEnvelope: Decodable {
        let status: String?
        let response: String?
        let error: String?
        let account: String?
        let command: UsageCLICommand?
    }

    private struct UsageCLICommand: Decodable {
        let name: String?
        let data: UsageCLIData?
    }

    private struct UsageCLIData: Decodable {
        let account: String?
        let groups: [UsageCLIGroup]?
    }

    private struct UsageCLIGroup: Decodable {
        let name: String
        let buckets: [UsageCLIBucket]?
    }

    private struct UsageCLIBucket: Decodable {
        let id: String?
        let name: String
        let window: String?
        let remaining_fraction: Double?
        let reset_time: String?
    }

    private static func classifyFailure(stdout: String, stderr: String) -> ProviderError {
        let combined = (stdout + "\n" + stderr).lowercased()
        if combined.contains("not signed in") || combined.contains("sign in")
            || combined.contains("unauthenticated") || combined.contains("login") {
            return .notSignedIn("agy")
        }
        if combined.contains("no such host") || combined.contains("network is unreachable")
            || combined.contains("offline") || combined.contains("dial tcp") {
            return .networkUnavailable("agy usage")
        }
        return .invalidResponse("agy usage")
    }

    private static func hashAccount(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let identity = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard identity.wholeMatch(of: #/[^\s@]+@[^\s@]+\.[^\s@]+/#) != nil else { return nil }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        guard let date = fractional.date(from: raw) ?? standard.date(from: raw),
              date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    private static func parseJSON(_ output: String, now: Date) throws -> UsageSnapshot {
        let invalid = ProviderError.invalidResponse("agy usage")
        guard let data = output.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(UsageCLIEnvelope.self, from: data) else {
            throw invalid
        }
        if let status = envelope.status, status.uppercased() != "SUCCESS" {
            throw classifyFailure(stdout: envelope.response ?? "", stderr: envelope.error ?? "")
        }
        guard envelope.command?.name == "usage",
              let groups = envelope.command?.data?.groups else {
            throw invalid
        }
        let accountID = hashAccount(envelope.command?.data?.account ?? envelope.account)
        var windows: [UsageWindow] = []
        for group in groups {
            let upper = group.name.uppercased()
            guard upper.hasPrefix("GEMINI ") || upper == "GEMINI" else { continue }
            for bucket in group.buckets ?? [] {
                guard let fraction = bucket.remaining_fraction,
                      fraction.isFinite, (0...1).contains(fraction) else { throw invalid }
                let remaining = fraction * 100
                let name = bucket.name.lowercased().hasPrefix(group.name.lowercased() + " ")
                    ? bucket.name
                    : group.name.capitalized + " · " + bucket.name
                let id = (group.name + " " + bucket.name).lowercased()
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    .joined(separator: "-")
                guard !windows.contains(where: { $0.id == id }) else { throw invalid }
                let reset = parseISO8601(bucket.reset_time)
                let duration: Int?
                switch bucket.window?.lowercased() {
                case "weekly": duration = 10080
                case "5h": duration = 300
                default:
                    duration = bucket.name.contains("Weekly") ? 10080 : bucket.name.contains("Five Hour") ? 300 : nil
                }
                windows.append(UsageWindow(id: id, name: name, usedPercent: 100 - remaining,
                                           resetsAt: reset, durationMinutes: duration))
            }
        }
        guard !windows.isEmpty else { throw invalid }
        return UsageSnapshot(provider: .gemini, plan: nil, windows: windows, fetchedAt: now,
                             source: "Antigravity CLI usage", accountID: accountID)
    }

    private static func parseLegacyTUI(_ output: String, now: Date) throws -> UsageSnapshot {
        let plain = output.replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        let lines = plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let invalid = ProviderError.invalidResponse("agy /usage")
        var group: String?
        var accountID: String?
        var windows: [UsageWindow] = []
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("Account: ") {
                let identity = String(line.dropFirst(9)).lowercased()
                if identity.wholeMatch(of: #/[^\s@]+@[^\s@]+\.[^\s@]+/#) != nil {
                    accountID = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
                }
            }
            if line == line.uppercased(), line.first?.isLetter == true {
                group = line.hasPrefix("GEMINI ") || line == "GEMINI" ? line : nil
                continue
            }
            guard let group, line.hasSuffix("Limit Remaining") || line.hasSuffix(" Limit") else { continue }
            guard index + 1 < lines.count,
                  let match = lines[index + 1].wholeMatch(of: #/\[[█░ ]+\]\s+([0-9]+(?:\.[0-9]+)?)%/#),
                  let remaining = Double(match.1), (0...100).contains(remaining) else { throw invalid }
            let name = line.lowercased().hasPrefix(group.lowercased() + " ") ? line : group.capitalized + " · " + line
            let id = (group + " " + line).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
            guard !windows.contains(where: { $0.id == id }) else { throw invalid }
            var reset: Date?
            if index + 2 < lines.count, lines[index + 2].hasPrefix("Refreshes in ") {
                let duration = lines[index + 2].dropFirst(13)
                var minutes = 0
                for part in duration.split(separator: " ") {
                    guard let n = Int(part.dropLast()), (0...525600).contains(n) else { throw invalid }
                    switch part.last {
                    case "h": minutes += n * 60
                    case "m": minutes += n
                    case "d": minutes += n * 1440
                    default: throw invalid
                    }
                }
                reset = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60 + Double(minutes * 60))
            }
            let duration = line.contains("Weekly") ? 10080 : line.contains("Five Hour") ? 300 : nil
            windows.append(UsageWindow(id: id, name: name, usedPercent: 100 - remaining, resetsAt: reset, durationMinutes: duration))
        }
        guard !windows.isEmpty else { throw invalid }
        return UsageSnapshot(provider: .gemini, plan: nil, windows: windows, fetchedAt: now,
                             source: "Antigravity CLI /usage", accountID: accountID)
    }
}
