import Foundation
import QuotaBarCore
import ServiceManagement

extension CodexMeterPeriod {
    var title: String {
        switch self {
        case .fiveHours: "5 hodín"
        case .sevenDays: "7 dní"
        }
    }
}

enum MenuBarMode: String, CaseIterable, Identifiable {
    case concentric, columns, semicircles, claude, codex, gemini, iconOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .concentric: "Sústredné prstence"
        case .columns: "Zvislé stĺpce"
        case .semicircles: "Polkruhy"
        case .claude: "Iba Claude"
        case .codex: "Iba Codex"
        case .gemini: "Iba Gemini"
        case .iconOnly: "Iba ikona QuotaBar"
        }
    }
    var hasCenterMark: Bool { self == .concentric || self == .semicircles }

    var providers: [ProviderKind] {
        switch self {
        case .claude: [.claude]
        case .codex: [.codex]
        case .gemini: [.gemini]
        case .concentric, .columns: [.claude, .codex, .gemini]
        case .semicircles: [.claude, .codex]
        case .iconOnly: []
        }
    }
    func providers(for enabled: Set<ProviderKind>) -> [ProviderKind] {
        let ordered = ProviderKind.allCases.filter(enabled.contains)
        if self == .semicircles { return Array(ordered.prefix(2)) }
        return providers.filter(enabled.contains)
    }

    func explanation(for enabled: Set<ProviderKind>, codexPeriod: CodexMeterPeriod, showsRemaining: Bool) -> String {
        let names = providers(for: enabled).map {
            switch $0 {
            case .claude: "Claude 5 h"
            case .codex: "Codex \(codexPeriod.title)"
            case .gemini: "Gemini 5 h"
            }
        }.joined(separator: ", ")
        if enabled.isEmpty { return "Sledovanie je vypnuté." }
        let quota = showsRemaining ? "Zostávajúca kvóta" : "Využitá kvóta"
        return switch self {
        case .concentric: "\(quota) od vonkajšieho prstenca: \(names)."
        case .columns: "\(quota) zľava: \(names)."
        case .claude, .codex, .gemini: "\(quota): \(names)."
        case .iconOnly: "Kliknutím na ikonu otvoríš prehľad kvót."
        case .semicircles: "\(quota): \(names)."
        }
    }
}

@MainActor
final class AppPreferences: ObservableObject {
    private enum Key {
        static let showsCenterMark = "showsCenterMark"
        static let showsRemainingQuota = "showsRemainingQuota"
        static let menuBarMode = "menuBarMode"
        static let codexMeterPeriod = "codexMeterPeriod"
        static let launchAtLogin = "launchAtLogin"
        static let notification75 = "notification75"
        static let notification90 = "notification90"
        static let notification100 = "notification100"
        static let notificationReset = "notificationReset"
        static let defaultsRegistered = "defaultsRegistered"
    }

    @Published private(set) var enabledProviders: Set<ProviderKind>
    static func monitoredProviders(in defaults: UserDefaults) -> Set<ProviderKind> {
        guard let saved = defaults.stringArray(forKey: "monitoredProviders") else { return Set(ProviderKind.allCases) }
        return Set(saved.compactMap(ProviderKind.init(rawValue:)))
    }

    var availableModes: [MenuBarMode] {
        MenuBarMode.allCases.filter { $0 == .iconOnly || !$0.providers(for: enabledProviders).isEmpty }
    }
    var effectiveMode: MenuBarMode {
        availableModes.contains(menuBarMode) ? menuBarMode : (enabledProviders.isEmpty ? .iconOnly : .concentric)
    }

    func setMonitoring(_ kind: ProviderKind, enabled: Bool) {
        if enabled { enabledProviders.insert(kind) } else { enabledProviders.remove(kind) }
        defaults.set(enabledProviders.map(\.rawValue).sorted(), forKey: "monitoredProviders")
    }

    @Published var menuBarMode: MenuBarMode {
        didSet { defaults.set(menuBarMode.rawValue, forKey: Key.menuBarMode) }
    }

    @Published var codexMeterPeriod: CodexMeterPeriod {
        didSet { defaults.set(codexMeterPeriod.rawValue, forKey: Key.codexMeterPeriod) }
    }

    @Published var showsRemainingQuota: Bool {
        didSet { defaults.set(showsRemainingQuota, forKey: Key.showsRemainingQuota) }
    }

    @Published var showsCenterMark: Bool {
        didSet { defaults.set(showsCenterMark, forKey: Key.showsCenterMark) }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Key.launchAtLogin)
            updateLaunchAtLogin()
        }
    }
    @Published var notification75: Bool { didSet { defaults.set(notification75, forKey: Key.notification75) } }
    @Published var notification90: Bool { didSet { defaults.set(notification90, forKey: Key.notification90) } }
    @Published var notification100: Bool { didSet { defaults.set(notification100, forKey: Key.notification100) } }
    @Published var notificationReset: Bool { didSet { defaults.set(notificationReset, forKey: Key.notificationReset) } }
    @Published private(set) var launchAtLoginError: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabledProviders = Self.monitoredProviders(in: defaults)
        showsRemainingQuota = defaults.bool(forKey: Key.showsRemainingQuota)
        showsCenterMark = defaults.object(forKey: Key.showsCenterMark) as? Bool ?? true
        menuBarMode = defaults.string(forKey: Key.menuBarMode).flatMap(MenuBarMode.init(rawValue:)) ?? .concentric
        codexMeterPeriod = defaults.string(forKey: Key.codexMeterPeriod)
            .flatMap(CodexMeterPeriod.init(rawValue:)) ?? .sevenDays
        if !defaults.bool(forKey: Key.defaultsRegistered) {
            defaults.set(true, forKey: Key.launchAtLogin)
            defaults.set(true, forKey: Key.notification75)
            defaults.set(true, forKey: Key.notification90)
            defaults.set(true, forKey: Key.notification100)
            defaults.set(true, forKey: Key.notificationReset)
            defaults.set(true, forKey: Key.defaultsRegistered)
        }
        launchAtLogin = defaults.bool(forKey: Key.launchAtLogin)
        notification75 = defaults.bool(forKey: Key.notification75)
        notification90 = defaults.bool(forKey: Key.notification90)
        notification100 = defaults.bool(forKey: Key.notification100)
        notificationReset = defaults.bool(forKey: Key.notificationReset)
    }

    var enabledThresholds: [Int] {
        var values: [Int] = []
        if notification75 { values.append(75) }
        if notification90 { values.append(90) }
        if notification100 { values.append(100) }
        return values
    }

    func applyInitialLaunchAtLoginPreference() {
        guard launchAtLogin else { return }
        updateLaunchAtLogin()
    }

    private func updateLaunchAtLogin() {
        do {
            if launchAtLogin {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Launch at login could not be updated."
        }
    }
}
