import QuotaBarCore
import Foundation

struct CheckRunner {
    private(set) var passed = 0
    private(set) var failed = 0

    mutating func check(_ condition: @autoclosure () -> Bool, _ name: String) {
        if condition() {
            passed += 1
            print("PASS  \(name)")
        } else {
            failed += 1
            print("FAIL  \(name)")
        }
    }

    mutating func checkThrows(_ name: String, _ body: () throws -> Void) {
        do {
            try body()
            failed += 1
            print("FAIL  \(name)")
        } catch {
            passed += 1
            print("PASS  \(name)")
        }
    }
}

func snapshot(used: Double, reset: TimeInterval) -> UsageSnapshot {
    UsageSnapshot(
        provider: .codex,
        plan: "Pro",
        windows: [UsageWindow(
            id: "weekly",
            name: "Weekly",
            usedPercent: used,
            resetsAt: Date(timeIntervalSince1970: reset),
            durationMinutes: 10_080
        )],
        fetchedAt: Date(timeIntervalSince1970: 1)
    )
}

var runner = CheckRunner()

let high = UsageWindow(id: "high", name: "High", usedPercent: 125, resetsAt: nil, durationMinutes: nil)
let low = UsageWindow(id: "low", name: "Low", usedPercent: -5, resetsAt: nil, durationMinutes: nil)
runner.check(high.clampedUsedPercent == 100, "usage clamps above 100")
runner.check(high.remainingPercent == 0, "remaining clamps at zero")
runner.check(low.clampedUsedPercent == 0, "usage clamps below zero")
runner.check(UsageFormatting.percent(42.4) == "42%", "percentage formatting")

let highest = UsageSnapshot(
    provider: .codex,
    plan: "Pro",
    windows: [
        UsageWindow(id: "session", name: "Session", usedPercent: 95, resetsAt: nil, durationMinutes: 300),
        UsageWindow(id: "weekly", name: "Weekly", usedPercent: 72, resetsAt: nil, durationMinutes: 10_080)
    ],
    fetchedAt: Date()
)
runner.check(highest.highestUsedPercent == 95, "highest active usage selection")
runner.check(highest.meterWindow?.id == "weekly", "Codex selects weekly even when the short window is more exhausted")
runner.check(UsageSnapshot(provider: .codex, plan: nil, windows: [highest.windows[0]], fetchedAt: Date()).meterWindow == nil, "Codex requires a seven-day window")
let mixed = UsageSnapshot(provider: .claude, plan: nil, windows: [
    UsageWindow(id: "invalid", name: "Invalid", usedPercent: .nan, resetsAt: nil, durationMinutes: nil),
    UsageWindow(id: "claude-five_hour", name: "5-hour session", usedPercent: 80, resetsAt: nil, durationMinutes: 300),
    UsageWindow(id: "long", name: "Weekly", usedPercent: 25, resetsAt: nil, durationMinutes: 10080)
], fetchedAt: Date())
runner.check(mixed.meterWindow?.id == "claude-five_hour", "ring ignores nonfinite values and selects higher short window")
let weeklyDominates = UsageSnapshot(provider: .claude, plan: nil, windows: [
    UsageWindow(id: "claude-five_hour", name: "5-hour session", usedPercent: 15, resetsAt: nil, durationMinutes: 300),
    UsageWindow(id: "claude-seven_day", name: "Weekly", usedPercent: 95, resetsAt: nil, durationMinutes: 10080)
], fetchedAt: Date())
runner.check(weeklyDominates.meterWindow?.clampedUsedPercent == 15 && weeklyDominates.highestUsedPercent == 95,
    "Claude ring is fixed to 5-hour window while refresh still sees weekly risk")
let claudeWeeklyOnly = UsageSnapshot(provider: .claude, plan: nil, windows: [weeklyDominates.windows[1]], fetchedAt: Date())
runner.check(claudeWeeklyOnly.meterWindow == nil, "missing Claude session does not substitute weekly")
let invalidSession = UsageSnapshot(provider: .claude, plan: nil, windows: [
    UsageWindow(id: "claude-five_hour", name: "Session", usedPercent: .infinity, resetsAt: nil, durationMinutes: 300),
    weeklyDominates.windows[1]
], fetchedAt: Date())
runner.check(invalidSession.meterWindow == nil, "nonfinite Claude session is unavailable")
let emptySnapshot = UsageSnapshot(provider: .codex, plan: nil, windows: [], fetchedAt: Date())
runner.check(emptySnapshot.meterWindow == nil && emptySnapshot.highestUsedPercent == 0, "empty snapshot has no ring window")


let codexResult: [String: Any] = [
    "rateLimits": [
        "limitId": "codex",
        "planType": "pro",
        "primary": ["usedPercent": 34, "windowDurationMins": 300, "resetsAt": 2_000_000_000],
        "secondary": ["usedPercent": 51, "windowDurationMins": 10_080, "resetsAt": 2_000_100_000]
    ],
    "rateLimitsByLimitId": [
        "codex": ["limitId": "codex"],
        "special": [
            "limitId": "special",
            "limitName": "Special model",
            "primary": ["usedPercent": 12, "windowDurationMins": 300]
        ]
    ]
]
do {
    let decoded = try CodexUsageDecoder.decode(rateLimitResult: codexResult, accountResult: nil, now: Date(timeIntervalSince1970: 1))
    runner.check(decoded.plan == "Pro", "Codex plan decoding")
    runner.check(decoded.windows.count == 3, "Codex main and model windows")
    runner.check(decoded.windows.map(\.name) == ["5-hour session", "Weekly", "Special model · 5-hour session"], "Codex window naming")
} catch {
    runner.check(false, "Codex valid response decoding")
}
runner.checkThrows("Codex malformed response rejection") {
    _ = try CodexUsageDecoder.decode(rateLimitResult: [:], accountResult: nil, now: Date())
}

let rpcLine2 = #"{"id":2,"result":{"account":{"type":"chatgpt","email":"redacted@example.test","planType":"plus"},"requiresOpenaiAuth":true}}"#
let rpcLine3 = #"{"id":3,"result":{"rateLimits":{"planType":"plus","primary":{"usedPercent":7,"windowDurationMins":300}}}}"#
do {
    let rpcSnapshot = try CodexUsageDecoder.decodeRPCStream(Data("\(rpcLine2)\n\(rpcLine3)\n".utf8), now: Date())
    runner.check(rpcSnapshot.plan == "Plus" && rpcSnapshot.windows.first?.usedPercent == 7, "Codex JSON-RPC stream decoding")
} catch {
    runner.check(false, "Codex JSON-RPC stream decoding")
}

let claudeJSON = #"""
{
  "subscription_type": "max_5x",
  "five_hour": {"utilization": 24.5, "resets_at": "2030-01-01T10:00:00Z"},
  "seven_day": {"utilization": 62, "resets_at": "2030-01-07T10:00:00Z"},
  "seven_day_sonnet": {"utilization": 18, "resets_at": "2030-01-07T10:00:00Z"}
}
"""#.data(using: .utf8)!
do {
    let decoded = try ClaudeUsageDecoder.decode(claudeJSON, planHint: nil, now: Date())
    runner.check(decoded.plan == "Max 5x", "Claude plan decoding")
    runner.check(decoded.windows.map(\.name) == ["5-hour session", "Weekly", "Sonnet weekly"], "Claude quota window decoding")
    runner.check(decoded.windows.first?.resetsAt != nil, "Claude reset date decoding")
} catch {
    runner.check(false, "Claude valid response decoding")
}

runner.checkThrows("Claude malformed response rejection") {
    _ = try ClaudeUsageDecoder.decode(Data("{}".utf8), planHint: nil, now: Date())
}

let thresholdEvents = AlertEngine.events(
    previous: snapshot(used: 70, reset: 100),
    current: snapshot(used: 92, reset: 100),
    enabledThresholds: [75, 90, 100],
    resetEnabled: true
)
runner.check(thresholdEvents.compactMap(\.threshold) == [75, 90], "notification threshold crossings")

let resetEvents = AlertEngine.events(
    previous: snapshot(used: 90, reset: 100),
    current: snapshot(used: 2, reset: 200),
    enabledThresholds: [],
    resetEnabled: true
)
runner.check(resetEvents == [UsageAlert(kind: .reset, provider: .codex, windowName: "Weekly", threshold: nil)], "confirmed reset notification")
runner.check(
    AlertEngine.events(previous: nil, current: snapshot(used: 100, reset: 100), enabledThresholds: [75, 90, 100], resetEnabled: true).isEmpty,
    "first refresh notification suppression"
)

// Regression: a noisy child must not block on a full stdout/stderr pipe.
do {
    let result = try ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "dd if=/dev/zero bs=65536 count=4 2>/dev/null; dd if=/dev/zero bs=65536 count=4 1>&2 2>/dev/null"], timeout: 3)
    runner.check(result.stdout.count == 262_144 && result.stderr.count == 262_144, "drain full stdout and stderr pipes")
} catch { runner.check(false, "drain full stdout and stderr pipes") }
let timeoutStart = Date()
runner.checkThrows("kill child ignoring SIGTERM") {
    _ = try ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "trap '' TERM; while :; do :; done"], timeout: 0.15)
}
runner.check(Date().timeIntervalSince(timeoutStart) < 3, "subprocess timeout remains bounded")
let measuredAt = Date(timeIntervalSince1970: 2_000_000_000)
let measured = UsageSnapshot(provider: .codex, plan: nil, windows: [
    UsageWindow(id: "session", name: "Weekly", usedPercent: 31, resetsAt: measuredAt.addingTimeInterval(300), durationMinutes: 10080)
], fetchedAt: measuredAt, source: "fixture", account: "fixture")
let fresh = ProviderDisplayState(provider: .codex, snapshot: measured, errorMessage: nil, isRefreshing: false, isStale: false)
runner.check(fresh.meterValue(at: measuredAt) == 31, "fresh meter uses reported quota")
let fiveHourWindow = UsageWindow(id: "five-hour", name: "5-hour session", usedPercent: 64,
                                 resetsAt: measuredAt.addingTimeInterval(600), durationMinutes: 300)
let bothPeriods = UsageSnapshot(provider: .codex, plan: nil, windows: measured.windows + [fiveHourWindow],
                                fetchedAt: measuredAt)
let codexMeter = ProviderDisplayState(provider: .codex, snapshot: bothPeriods, errorMessage: nil,
                                      isRefreshing: false, isStale: false)
runner.check(codexMeter.meterValue(at: measuredAt, codexPeriod: .fiveHours) == 64
    && codexMeter.meterValue(at: measuredAt, codexPeriod: .sevenDays) == 31,
    "Codex meter follows the selected period")
runner.check(fresh.meterValue(at: measuredAt, codexPeriod: .fiveHours) == nil,
             "missing Codex period does not display a different quota")
runner.check(fresh.meterValue(at: measuredAt.addingTimeInterval(301)) == nil, "elapsed reset does not invent fresh quota")
let stale = ProviderDisplayState(provider: .codex, snapshot: measured, errorMessage: "Offline", isRefreshing: false, isStale: true)
runner.check(stale.meterValue(at: measuredAt) == nil && stale.snapshot?.fetchedAt == measuredAt, "stale data keeps original timestamp")
let unknown = ProviderDisplayState(provider: .claude, snapshot: nil, errorMessage: nil, isRefreshing: false, isStale: false)
runner.check(unknown.meterValue(at: measuredAt) == nil, "unknown quota is not zero")
runner.checkThrows("reject nonfinite Claude utilization") {
    _ = try ClaudeUsageDecoder.decode(Data(#"{"five_hour":{"utilization":"nan"}}"#.utf8), planHint: nil, now: measuredAt)
}
if let encoded = try? JSONEncoder().encode(measured), let decoded = try? JSONDecoder().decode(UsageSnapshot.self, from: encoded) {
    runner.check(decoded.source == "fixture" && decoded.account == "fixture", "snapshot source/account round trip")
} else { runner.check(false, "snapshot source/account round trip") }

let quiet = UsageSnapshot(provider: .codex, plan: nil, windows: [
    UsageWindow(id: "weekly", name: "Weekly", usedPercent: 30, resetsAt: measuredAt.addingTimeInterval(10_000), durationMinutes: 10_080)
], fetchedAt: measuredAt)
runner.check(RefreshPolicy.interval(previous: quiet, current: quiet, now: measuredAt) == 300, "quiet quota uses slower refresh")
runner.check(RefreshPolicy.interval(previous: nil, current: measured, now: measuredAt) == 60, "new or near-reset quota uses faster refresh")
runner.check(RefreshPolicy.retryInterval(failures: 20, error: .timedOut("test")) == 900, "retry delay is capped")
runner.check(RefreshPolicy.retryInterval(failures: 1, error: .rateLimited("test")) == 600, "rate limit has cooldown")
var ledger = AlertLedger()
let firstAlerts = ledger.take(previous: snapshot(used: 70, reset: 100), current: snapshot(used: 92, reset: 100), thresholds: [75,90], resetEnabled: true)
let repeated = ledger.take(previous: snapshot(used: 70, reset: 100), current: snapshot(used: 92, reset: 100), thresholds: [75,90], resetEnabled: true)
runner.check(firstAlerts.count == 2 && repeated.isEmpty, "deduplicate fluctuating threshold crossings")
if let encoded = try? JSONEncoder().encode(ledger), var restored = try? JSONDecoder().decode(AlertLedger.self, from: encoded) {
    runner.check(restored.take(previous: snapshot(used: 70, reset: 100), current: snapshot(used: 92, reset: 100), thresholds: [75,90], resetEnabled: true).isEmpty, "notification ledger survives restart")
}
let otherAccount = UsageSnapshot(provider: .codex, plan: nil, windows: snapshot(used: 99, reset: 100).windows, fetchedAt: measuredAt, account: "other")
runner.check(AlertEngine.events(previous: snapshot(used: 70, reset: 100), current: otherAccount, enabledThresholds: [90], resetEnabled: true).isEmpty, "account switch does not fabricate crossing")
runner.check(AlertEngine.events(previous: snapshot(used: 90, reset: 100), current: snapshot(used: 90, reset: 200), enabledThresholds: [], resetEnabled: true).isEmpty, "reset timestamp alone is not a confirmed reset")

var history = UsageHistory()
func historicalSnapshot(_ offset: TimeInterval, _ percent: Double, scope: String = "A", resetOffset: TimeInterval = 3600) -> UsageSnapshot {
    UsageSnapshot(provider: .codex, plan: nil, windows: [
        UsageWindow(id: "session", name: "Session", usedPercent: percent, resetsAt: measuredAt.addingTimeInterval(resetOffset), durationMinutes: 60)
    ], fetchedAt: measuredAt.addingTimeInterval(offset), accountID: scope)
}
for i in 0...4 { history.append(historicalSnapshot(Double(i) * 300, Double(i) * 10), maximumSamples: 3) }
runner.check(history.samples.count == 3, "history sample count is bounded")
let latest = historicalSnapshot(1200, 40)
let series = history.series(for: latest, window: latest.windows[0])
runner.check(UsageForecast.estimate(samples: series, now: measuredAt.addingTimeInterval(1200)) != nil, "forecast needs recent multi-point history")
runner.check(UsageForecast.estimate(samples: Array(series.prefix(2)), now: measuredAt.addingTimeInterval(1200)) == nil, "two samples do not produce forecast")
runner.check(UsageForecast.estimate(samples: series, now: measuredAt.addingTimeInterval(1901)) == nil, "stale history suppresses forecast")
let accountB = historicalSnapshot(1200, 40, scope: "B")
runner.check(history.series(for: accountB, window: accountB.windows[0]).isEmpty, "history isolates accounts")
let newCycle = historicalSnapshot(1200, 2, resetOffset: 7200)
runner.check(history.series(for: newCycle, window: newCycle.windows[0]).isEmpty, "history isolates reset cycles")
var decreasing = UsageHistory()
for (offset, value) in [(0.0,10.0),(300.0,50.0),(600.0,20.0)] { decreasing.append(historicalSnapshot(offset,value)) }
runner.check(UsageForecast.estimate(samples: decreasing.samples, now: measuredAt.addingTimeInterval(600)) == nil, "decreasing usage suppresses extrapolation")
history.prune(now: measuredAt.addingTimeInterval(31 * 86_400))
runner.check(history.samples.isEmpty, "history retention removes old samples")
runner.check(UsageForecast.evenUsePercent(window: latest.windows[0], at: measuredAt.addingTimeInterval(1800)) == 50, "even-use guide uses window duration")

do {
    let dynamic = try ClaudeUsageDecoder.decode(Data(#"{"seven_day_fable":{"utilization":21,"resets_at":"2035-01-01T00:00:00Z"}}"#.utf8), planHint: nil, now: measuredAt)
    runner.check(dynamic.windows.count == 1 && dynamic.windows[0].usedPercent == 21, "accept additional provider quota windows")
} catch { runner.check(false, "accept additional provider quota windows") }

runner.checkThrows("reject oversized subprocess input before launch") {
    _ = try ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 0"],
                              standardInput: Data(repeating: 0, count: 8192), timeout: 1)
}
let noReset = UsageWindow(id: "session", name: "Session", usedPercent: 40, resetsAt: nil, durationMinutes: 60)
runner.check(history.series(for: latest, window: noReset).isEmpty, "unknown reset does not join history cycles")

// Local session bridge never reads OAuth or stores unrecognized payload fields.
let bridgeDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaBarBridgeChecks-\(UUID().uuidString)")
let bridgeURL = bridgeDirectory.appendingPathComponent("usage.json")
func bridgeData(captured: Double = 2_000_000_000, percent: Double = 24, reset: Double = 2_000_001_000) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["version": 1, "capturedAt": captured,
        "rateLimits": [["kind": "five_hour", "percentUsed": percent, "resetsAt": reset],
                       ["kind": "seven_day", "percentUsed": 65, "resetsAt": 2_000_010_000]],
        "sessionID": "private-session", "prompt": "private-prompt", "accessToken": "private-token"])
}
runner.check(!ClaudeSessionUsageProvider().requiresNetwork && CodexUsageProvider().requiresNetwork,
             "local Claude bridge does not require network")
runner.checkThrows("missing local bridge is unavailable") { _ = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt) }
do {
    try ClaudeSessionUsageProvider.capture(data: bridgeData(), url: bridgeURL, now: measuredAt)
    let local = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt.addingTimeInterval(20))
    runner.check(local.meterWindow?.usedPercent == 24 && local.windows.count == 2, "local bridge decodes reported quotas")
    runner.check(local.fetchedAt == measuredAt && local.source == ClaudeSessionUsageProvider.sourceName,
                 "reading local cache preserves measurement time and source")
    runner.check(local.account == nil && local.accountID == nil, "local session ID is not account identity")
    let saved = try Data(contentsOf: bridgeURL)
    let text = String(decoding: saved, as: UTF8.self)
    runner.check(!text.contains("private-") && !text.contains("sessionID") && !text.contains("prompt"),
                 "bridge cache discards credentials and conversation fields")
    let permissions = try FileManager.default.attributesOfItem(atPath: bridgeURL.path)[.posixPermissions] as? NSNumber
    runner.check(permissions?.intValue == 0o600, "bridge cache is owner-only")
    let idleAt = measuredAt.addingTimeInterval(601)
    let idleSnapshot = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: idleAt)
    let idleState = ProviderDisplayState(provider: .claude, snapshot: idleSnapshot, errorMessage: nil, isRefreshing: false, isStale: false)
    runner.check(idleState.hasStaleData(at: idleAt) && idleState.meterValue(at: idleAt) == 24 && idleSnapshot.fetchedAt == measuredAt,
                 "idle Claude retains last known ring without restamping freshness")
    runner.check(idleState.meterValue(at: measuredAt.addingTimeInterval(1001)) == nil,
                 "idle Claude ring disappears only after its own reset")
    var stopped = idleState; stopped.isInactive = true
    runner.check(stopped.meterValue(at: idleAt) == nil, "inactive Claude still hides last known ring")
    var invalidBridge = idleState; invalidBridge.errorMessage = "Invalid local bridge"
    runner.check(invalidBridge.meterValue(at: idleAt) == nil, "invalid bridge cannot reuse last known ring")
    runner.checkThrows("bridge rejects future measurement") {
        try ClaudeSessionUsageProvider.capture(data: bridgeData(captured: 2_000_000_006), url: bridgeURL, now: measuredAt)
    }
    runner.checkThrows("bridge rejects out of range percent") {
        try ClaudeSessionUsageProvider.capture(data: bridgeData(percent: 101), url: bridgeURL, now: measuredAt)
    }
    runner.checkThrows("bridge rejects malformed JSON") {
        try ClaudeSessionUsageProvider.capture(data: Data("{}".utf8), url: bridgeURL, now: measuredAt)
    }
    runner.checkThrows("bridge bounds JSON input") {
        try ClaudeSessionUsageProvider.capture(data: Data(repeating: 32, count: 32_769), url: bridgeURL, now: measuredAt)
    }
    runner.check((try? Data(contentsOf: bridgeURL)) == saved, "rejected bridge capture retains prior cache")
    try ClaudeSessionUsageProvider.capture(data: bridgeData(captured: 1_999_999_999, percent: 80), url: bridgeURL, now: measuredAt)
    runner.check((try? Data(contentsOf: bridgeURL)) == saved, "older session capture cannot replace newer reading")
    let emptyBridge = Data(#"{"version":1,"capturedAt":2000000000,"rateLimits":[]}"#.utf8)
    try ClaudeSessionUsageProvider.capture(data: emptyBridge, url: bridgeURL, now: measuredAt)
    runner.checkThrows("empty bridge tombstone invalidates prior fresh usage") {
        _ = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt)
    }
    let noResetBridge = Data(#"{"version":1,"capturedAt":2000000000,"rateLimits":[{"kind":"five_hour","percentUsed":37}]}"#.utf8)
    try ClaudeSessionUsageProvider.capture(data: noResetBridge, url: bridgeURL, now: measuredAt)
    let resetUnknown = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt)
    runner.check(resetUnknown.meterWindow?.usedPercent == 37 && resetUnknown.meterWindow?.resetsAt == nil,
                 "optional bridge reset preserves known usage without inventing reset time")
    runner.checkThrows("old unknown-reset window cannot remain visible indefinitely") {
        _ = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt.addingTimeInterval(601))
    }
    runner.checkThrows("invalid provided bridge reset is rejected") {
        try ClaudeSessionUsageProvider.capture(data: Data(#"{"version":1,"capturedAt":2000000000,"rateLimits":[{"kind":"five_hour","percentUsed":37,"resetsAt":-1}]}"#.utf8), url: bridgeURL, now: measuredAt)
    }
    try ClaudeSessionUsageProvider.capture(data: bridgeData(reset: 1_999_999_999), url: bridgeURL, now: measuredAt)
    let partial = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt)
    runner.check(partial.windows.count == 1 && partial.meterWindow == nil, "expired 5-hour window never substitutes weekly")
    runner.checkThrows("expired bridge windows unavailable") {
        _ = try ClaudeSessionUsageProvider.load(url: bridgeURL, now: measuredAt.addingTimeInterval(11_000))
    }
} catch { runner.check(false, "local bridge fixture: \(error.localizedDescription)") }
try? FileManager.default.removeItem(at: bridgeDirectory)

let geminiFixture = """
Account: fixture@example.test
GEMINI MODELS
Models within this group: Gemini Neon, Gemini Flash
Weekly Limit Remaining
[██░] 20.25%
Refreshes in 2h 17m
Five Hour Limit Remaining
[███] 100.00%
Quota available
CLAUDE AND GPT MODELS
Weekly Limit Remaining
[░░░] 0.00%
GEMINI 4 ARGON
Gemini 4 Argon Weekly Limit
[░░░] 0.00%
Quota available
"""
do {
    let now = Date(timeIntervalSince1970: 6000)
    let result = try GeminiAntigravityUsageProvider.parse(geminiFixture, now: now)
    runner.check(result.windows.map(\.remainingPercent) == [20.25, 100, 0] && result.meterWindow == result.windows[1],
                 "Gemini groups, shared models, partner exclusion and exact extremes")
    runner.check(result.windows.first?.resetsAt == now.addingTimeInterval(137 * 60) && result.windows.last?.resetsAt == nil,
                 "Gemini countdown and absent reset")
    runner.check(UsageSnapshot(provider: .gemini, plan: nil, windows: [result.windows[0], result.windows[2]], fetchedAt: now).meterWindow == nil, "Gemini requires a five-hour window")
    runner.check(result.accountID?.count == 64, "Gemini history has an opaque account scope")
    runner.checkThrows("Gemini rejects coarse or malformed quota") {
        _ = try GeminiAntigravityUsageProvider.parse(geminiFixture.replacingOccurrences(of: "20.25%", with: "low"))
    }
} catch { runner.check(false, "Gemini fixture: \(error)") }

let geminiJSONFixture = """
{
  "status": "SUCCESS",
  "command": {
    "name": "usage",
    "data": {
      "groups": [
        {
          "name": "Gemini Models",
          "buckets": [
            {
              "id": "gemini-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 0.9425,
              "reset_time": "2026-12-13T18:52:34Z"
            },
            {
              "id": "gemini-5h",
              "name": "Five Hour Limit Remaining",
              "window": "5h",
              "remaining_fraction": 1.0,
              "reset_time": "1970-01-01T00:00:00Z"
            }
          ]
        },
        {
          "name": "Claude and GPT models",
          "buckets": [
            {
              "id": "3p-weekly",
              "name": "Weekly Limit Remaining",
              "window": "weekly",
              "remaining_fraction": 0.5,
              "reset_time": "2026-12-08T22:10:53Z"
            }
          ]
        }
      ]
    }
  }
}
"""
do {
    let now = Date(timeIntervalSince1970: 6000)
    let result = try GeminiAntigravityUsageProvider.parse(geminiJSONFixture, now: now)
    runner.check(result.windows.count == 2 && abs(result.windows[0].remainingPercent - 94.25) < 0.001 && result.windows[1].remainingPercent == 100,
                 "Gemini JSON parses remaining fractions and excludes partner groups")
    runner.check(result.meterWindow == result.windows[1] && result.windows[0].resetsAt != nil && result.windows[1].resetsAt == nil,
                 "Gemini JSON selects five-hour ring and treats epoch zero reset as absent")
    runner.checkThrows("Gemini JSON rejects out-of-range fraction") {
        _ = try GeminiAntigravityUsageProvider.parse(geminiJSONFixture.replacingOccurrences(of: "0.9425", with: "1.5"))
    }
} catch { runner.check(false, "Gemini JSON fixture: \(error)") }

runner.check(UpdateChecker.isVersion("v1.7.4", newerThan: "1.7.3")
             && UpdateChecker.isVersion("1.7.10", newerThan: "1.7.3")
             && UpdateChecker.isVersion("1.8", newerThan: "1.7.9")
             && !UpdateChecker.isVersion("1.7.3", newerThan: "1.7.3")
             && !UpdateChecker.isVersion("1.7.2", newerThan: "1.7.3")
             && !UpdateChecker.isVersion("development", newerThan: "1.7.3"),
             "UpdateChecker compares semantic versions cleanly")

do {
    let releaseJSON = Data(#"{"tag_name":"v1.7.4","html_url":"https://github.com/JaroMarko/QuotaBar/releases/tag/v1.7.4","draft":false,"prerelease":false}"#.utf8)
    let update = try UpdateChecker.parseRelease(releaseJSON, currentVersion: "1.7.3")
    runner.check(update?.version == "1.7.4" && update?.brewCommand == "brew update && brew upgrade --cask quotabar",
                 "UpdateChecker detects newer GitHub release")
    let sameVersion = try UpdateChecker.parseRelease(releaseJSON, currentVersion: "1.7.4")
    runner.check(sameVersion == nil,
                 "UpdateChecker returns nil when already up to date")
    let prereleaseJSON = Data(#"{"tag_name":"v1.8.0","html_url":"https://github.com/JaroMarko/QuotaBar/releases/tag/v1.8.0","draft":false,"prerelease":true}"#.utf8)
    let prerelease = try UpdateChecker.parseRelease(prereleaseJSON, currentVersion: "1.7.3")
    runner.check(prerelease == nil,
                 "UpdateChecker ignores prereleases")
    let untrustedJSON = Data(#"{"tag_name":"v1.7.4","html_url":"https://evil.example/QuotaBar","draft":false,"prerelease":false}"#.utf8)
    runner.checkThrows("UpdateChecker rejects non-repo release URLs") {
        _ = try UpdateChecker.parseRelease(untrustedJSON, currentVersion: "1.7.3")
    }
} catch { runner.check(false, "UpdateChecker fixture: \(error)") }

print("\nQuotaBar checks: \(runner.passed) passed, \(runner.failed) failed")
if runner.failed > 0 { exit(1) }

if CommandLine.arguments.contains("--live-codex") {
    final class LockedResult: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false

        func set(_ value: Bool) {
            lock.lock()
            stored = value
            lock.unlock()
        }

        func get() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    let completion = DispatchSemaphore(value: 0)
    let result = LockedResult()
    Task.detached {
        do {
            let live = try await CodexUsageProvider().fetch()
            print("PASS  live Codex RPC returned \(live.windows.count) quota window(s)")
            result.set(!live.windows.isEmpty)
        } catch {
            print("FAIL  live Codex RPC: \(error.localizedDescription)")
        }
        completion.signal()
    }
    if completion.wait(timeout: .now() + 35) == .timedOut {
        print("FAIL  live Codex RPC timed out")
        exit(1)
    }
    if !result.get() { exit(1) }
}

if CommandLine.arguments.contains("--live-claude") {
    final class ClaudeLockedResult: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = false

        func set(_ value: Bool) {
            lock.lock()
            stored = value
            lock.unlock()
        }

        func get() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    let completion = DispatchSemaphore(value: 0)
    let result = ClaudeLockedResult()
    Task.detached {
        do {
            let live = try await ClaudeSessionUsageProvider().fetch()
            print("PASS  local Claude bridge returned \(live.windows.count) quota window(s)")
            result.set(!live.windows.isEmpty)
        } catch {
            print("FAIL  local Claude bridge: \(error.localizedDescription)")
        }
        completion.signal()
    }
    if completion.wait(timeout: .now() + 35) == .timedOut {
        print("FAIL  local Claude bridge timed out")
        exit(1)
    }
    if !result.get() { exit(1) }
}

// Isolated fixtures verify the hybrid source without real credentials or HTTP calls.
let hybridDone = DispatchSemaphore(value: 0)
final class HybridCheckResult: @unchecked Sendable {
    private let lock = NSLock(); private var value = false
    func set(_ result: Bool) { lock.lock(); defer { lock.unlock() }; value = result }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
let hybridResult = HybridCheckResult()
Task.detached { hybridResult.set(await verifyClaudeHybrid()); hybridDone.signal() }
if hybridDone.wait(timeout: .now() + 20) == .timedOut || !hybridResult.get() { exit(1) }
if CommandLine.arguments.contains("--live-hybrid-claude") {
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do {
            let snapshot = try await ClaudeHybridUsageProvider(defaults: UserDefaults(suiteName: "com.jaroslavmarko.planmeter")!).fetch()
            print("Live hybrid Claude: source=\(snapshot.source ?? "unknown"), windows=\(snapshot.windows.count), notice=\(snapshot.notice ?? "none")")
        } catch { print("Live hybrid Claude: \(error.localizedDescription)") }
        done.signal()
    }
    if done.wait(timeout: .now() + 30) == .timedOut { print("Live hybrid Claude probe timed out"); exit(1) }
}

if CommandLine.arguments.contains("--live-gemini") {
    let done = DispatchSemaphore(value: 0)
    let passed = HybridCheckResult()
    Task.detached {
        do {
            let snapshot = try await GeminiAntigravityUsageProvider().fetch()
            for window in snapshot.windows {
                print("\(window.name): \(String(format: "%.2f", window.remainingPercent))% left")
            }
            passed.set(true)
        } catch { print("FAIL Gemini /usage: \(error.localizedDescription)") }
        done.signal()
    }
    if done.wait(timeout: .now() + 40) == .timedOut || !passed.get() { exit(1) }
}
