import AppKit
import Foundation
import QuotaBarCore

@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    @Published private(set) var availableUpdate: ReleaseUpdate?
    @Published private(set) var isChecking = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var dismissedVersion: String?

    private let defaults: UserDefaults
    private var timer: Timer?

    private enum Keys {
        static let lastCheckedAt = "updateChecker.lastCheckedAt"
        static let dismissedVersion = "updateChecker.dismissedVersion"
    }

    init(defaults: UserDefaults = UserDefaults(suiteName: "com.jaroslavmarko.planmeter") ?? .standard) {
        self.defaults = defaults
        self.dismissedVersion = defaults.string(forKey: Keys.dismissedVersion)
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    var visibleUpdate: ReleaseUpdate? {
        guard let availableUpdate, dismissedVersion != availableUpdate.version else { return nil }
        return availableUpdate
    }

    func start() {
        Task { await checkIfDue() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: UpdateChecker.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkIfDue() }
        }
    }

    func checkIfDue(now: Date = Date()) async {
        if let last = defaults.object(forKey: Keys.lastCheckedAt) as? Date,
           now.timeIntervalSince(last) < UpdateChecker.checkInterval {
            return
        }
        await checkNow(userInitiated: false)
    }

    func checkNow(userInitiated: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        if userInitiated { statusMessage = nil }
        defer { isChecking = false }
        do {
            let update = try await UpdateChecker.checkLatest(currentVersion: currentVersion)
            defaults.set(Date(), forKey: Keys.lastCheckedAt)
            availableUpdate = update
            if let update {
                if userInitiated {
                    dismissedVersion = nil
                    defaults.removeObject(forKey: Keys.dismissedVersion)
                }
                statusMessage = "Dostupná verzia \(update.version)."
            } else if userInitiated {
                statusMessage = "QuotaBar \(currentVersion) je aktuálna."
            }
        } catch {
            if userInitiated {
                statusMessage = "Nepodarilo sa skontrolovať aktualizácie."
            }
        }
    }

    func dismiss(_ version: String) {
        dismissedVersion = version
        defaults.set(version, forKey: Keys.dismissedVersion)
    }

    func copyBrewCommand(_ update: ReleaseUpdate) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(update.brewCommand, forType: .string)
    }
}
