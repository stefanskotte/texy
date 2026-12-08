import AppKit

/// What the Updates pane uses of `Updater`: exactly its members, so `extension Updater: Updating {}`
/// is all the binding needs. With no updater the pane shows its controls disabled.
@MainActor
protocol Updating: AnyObject {
    /// False until `startDeferred` has created Sparkle's updater (a few seconds after launch).
    var isStarted: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var lastUpdateCheckDate: Date? { get }
    var currentVersion: String { get }
    /// User-initiated check, with Sparkle's own UI. Starts the updater first if it hasn't started.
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

    /// Posted by the updater when it starts and after each check, so an open pane stays current.
    private let changeNotification: Notification.Name?

    init(updater: Updating?, changeNotification: Notification.Name? = nil) {
        self.updater = updater
        self.changeNotification = changeNotification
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
        if let changeNotification {   // a selector observer is removed with the pane
            NotificationCenter.default.addObserver(self, selector: #selector(updaterDidChange(_:)),
                                                   name: changeNotification, object: nil)
        }
        refresh()
    }

    /// Posted on the main thread (the updater is main-actor).
    @objc private func updaterDidChange(_ note: Notification) { refresh() }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    override func refresh() {
        let bundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        versionLabel.stringValue = "Texy \(updater?.currentVersion ?? bundleVersion)"
        // Check Now works before Sparkle has started: it starts it, then checks.
        checkNow.isEnabled = updater != nil
        guard let updater, updater.isStarted else {
            // No updater in this build, or Sparkle not created yet (it starts after launch, off the
            // launch path): its settings can't be read yet.
            for control in [autoCheck, autoInstall] { control?.isEnabled = false }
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
        lastCheck.stringValue = updater.lastUpdateCheckDate.map {
            "Last checked " + $0.formatted(date: .abbreviated, time: .shortened)
        } ?? "Never checked"
    }
}
