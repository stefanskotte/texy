import AppKit

/// What the Updates pane uses of Task 16's `Updater` (plan Task 16, Interfaces): exactly those
/// members, so `extension Updater: Updating {}` is all the binding needs. Until then the pane has no
/// updater and shows its controls disabled.
@MainActor
protocol Updating: AnyObject {
    /// False until `startDeferred` has created Sparkle's updater (a few seconds after launch).
    var isStarted: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var lastUpdateCheckDate: Date? { get }
    var currentVersion: String { get }
    /// User-initiated check, with Sparkle's own UI.
    func checkForUpdates()
}

/// Updates: automatic check and automatic install toggles, Check Now, the version and the last check.
@MainActor
final class UpdatesPane: SettingsPane {
    private let updater: Updating?
    private var autoCheck: NSButton!
    private var autoInstall: NSButton!
    private var checkNow: NSButton!
    private let lastCheck = NSTextField(labelWithString: "")
    private let versionLabel = NSTextField(labelWithString: "")

    init(updater: Updating?) {
        self.updater = updater
        super.init(nibName: nil, bundle: nil)
        title = "Updates"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        autoCheck = .checkbox("Automatically check for updates") { [weak self] on in
            self?.updater?.automaticallyChecksForUpdates = on
            self?.refresh()
        }
        autoInstall = .checkbox("Automatically download and install updates") { [weak self] on in
            self?.updater?.automaticallyDownloadsUpdates = on
            self?.refresh()
        }
        checkNow = .push("Check Now") { [weak self] in
            self?.updater?.checkForUpdates()
            self?.refresh()
        }
        lastCheck.textColor = .secondaryLabelColor
        let checkRow = NSStackView(views: [checkNow, lastCheck])
        checkRow.spacing = 8

        let form = makeForm([
            ("", autoCheck), ("", autoInstall),
            ("", checkRow),
            ("Version:", versionLabel),
        ])
        form.row(at: 2).topPadding = 8
        form.row(at: 3).topPadding = 12
        view = makeRoot(height: 170, content: form, centered: true)
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    override func refresh() {
        let bundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        versionLabel.stringValue = "Texy \(updater?.currentVersion ?? bundleVersion)"
        guard let updater, updater.isStarted else {
            // No updater in this build, or Sparkle not created yet (it starts after launch, off the
            // launch path): nothing to read or drive.
            for control in [autoCheck, autoInstall, checkNow] { control?.isEnabled = false }
            autoCheck.state = .off
            autoInstall.state = .off
            lastCheck.stringValue = updater == nil ? "Updates are not available in this build."
                : "Updates start shortly after launch."
            return
        }
        autoCheck.isEnabled = true
        autoCheck.state = updater.automaticallyChecksForUpdates ? .on : .off
        autoInstall.isEnabled = updater.automaticallyChecksForUpdates
        autoInstall.state = updater.automaticallyDownloadsUpdates ? .on : .off
        checkNow.isEnabled = true
        lastCheck.stringValue = updater.lastUpdateCheckDate.map {
            "Last checked " + $0.formatted(date: .abbreviated, time: .shortened)
        } ?? "Never checked"
    }
}
