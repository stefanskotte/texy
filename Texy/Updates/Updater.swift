import Foundation
import Sparkle

/// In-app updates through Sparkle: Texy ▸ Check for Updates…, the Updates pane, and Sparkle's own
/// periodic check. The feed and the EdDSA public key are in Info.plist (project.yml); an update that
/// isn't signed with the matching private key is refused.
///
/// Startup (spec 9): nothing of Sparkle runs at launch. `startDeferred` is called after the first
/// frame and the session restore, and creates the updater only after a delay. "Check for Updates…"
/// before then starts it at once.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()

    /// Posted when the updater starts and when an update cycle finishes ("Last checked" changes).
    static let didChangeNotification = Notification.Name("TexyUpdaterDidChange")

    /// User default that points the updater at another feed, for testing a release before it is
    /// published (or a local file). Updates from it must still carry a valid signature.
    nonisolated static let feedOverrideKey = "TexyUpdateFeedURL"

    private var controller: SPUStandardUpdaterController?
    private var startTask: Task<Void, Never>?

    private override init() { super.init() }

    /// True once Sparkle's updater exists and was started.
    var isStarted: Bool { controller != nil }

    /// Creates and starts the updater after `delay`, at low priority. Calling it again does nothing.
    func startDeferred(after delay: Duration = .seconds(3)) {
        guard controller == nil, startTask == nil else { return }
        startTask = Task(priority: .background) { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            self?.startNow()
        }
    }

    private func startNow() {
        startTask?.cancel()
        startTask = nil
        guard controller == nil else { return }
        let created = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller = created
        created.startUpdater()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    /// User-initiated check, with Sparkle's own UI. Starts the updater first if needed.
    func checkForUpdates() {
        startNow()
        controller?.checkForUpdates(nil)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    var lastUpdateCheckDate: Date? { controller?.updater.lastUpdateCheckDate }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}

extension Updater: SPUUpdaterDelegate {
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        let override = UserDefaults.standard.string(forKey: Self.feedOverrideKey)
        return override?.isEmpty == false ? override : nil
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Task { @MainActor in
            NotificationCenter.default.post(name: Updater.didChangeNotification, object: Updater.shared)
        }
    }
}

extension Updater: Updating {}
