import AppKit
import CurtainCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let shortcut = Shortcut.standard
    private let shortcuts = GlobalShortcutManager()
    private lazy var curtain = CurtainController(shortcuts: shortcuts)
    private var menu: MenuBarController?
    private var options = CurtainOptions(defaults: .standard)
    private var signalSources: [DispatchSourceSignal] = []
    private let updatePrompts = AlertPrompts()
    private var updater: Updater?
    /// The menu's Close Curtain waits a moment for the menu to go; no update may start in that moment.
    private var closePending = false
    /// When the curtain last finished opening (or the app started), in seconds of system uptime.
    private var openSince = ProcessInfo.processInfo.systemUptime
    /// How many times the curtain has started to close since launch.
    private var closes = 0
    /// The controller's brightness restore record; read only, to hold back automatic restarts.
    private let restoreRecord = RestoreStore.standard().url

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if args.contains("--probe") { probe(); return }

        curtain.recoverIfNeeded()
        // A logout, `kill` or Ctrl-C restores the lights before exiting; a crash is undone at the next launch.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.curtain.openImmediately() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
        curtain.options = { [unowned self] in options }
        curtain.onPhaseChange = { [unowned self] phase in
            if phase == .open {
                openSince = ProcessInfo.processInfo.systemUptime
            } else {
                // Each close starts a new period: an earlier click on Install then waits a full minute.
                if phase == .closing { closes += 1 }
                // Closing, closed or opening: no update window stays up behind the curtain.
                updatePrompts.dismissAll()
            }
        }
        let updater = Updater.live(
            prompts: updatePrompts, options: { [unowned self] in options },
            canAct: { [unowned self] in UpdateTiming.mayAct(phase: curtain.phase, closePending: closePending) },
            isQuiet: { [unowned self] in
                UpdateTiming.isQuiet(phase: curtain.phase, closePending: closePending, openSince: openSince,
                                     now: ProcessInfo.processInfo.systemUptime,
                                     restoreRecordExists: FileManager.default.fileExists(atPath: restoreRecord.path))
            },
            closeCount: { [unowned self] in closes })
        self.updater = updater

        let menu = MenuBarController(shortcut: shortcut)
        menu.onClose = { [unowned self] in
            closePending = true
            updatePrompts.dismissAll()
            // Let the menu finish closing before the screen goes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.closePending = false
                self.curtain.close()
            }
        }
        menu.onCheckForUpdates = { Task { await updater.check(userInitiated: true) } }
        menu.onInstallUpdate = { shown in Task { await updater.installPending(shown: shown) } }
        menu.onToggleOption = { [unowned self] key in
            // "Install Automatically" is greyed out, and shows off, while checking is off.
            options[key].toggle()
            options.save(to: .standard)
            refreshMenu()
        }
        menu.onToggleLogin = { [unowned self] in toggleLogin() }
        menu.onSoftwareInput = { InputGuard.requestAccess() }
        menu.onAbout = {
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel(options: [
                .credits: NSAttributedString(string: "Press Control–Option–C to close the curtain. Press Esc to open it.\nhttps://github.com/laldinsoft/curtain")
            ])
        }
        menu.onQuit = { NSApp.terminate(nil) }
        menu.onOpenMenu = { [unowned self] in refreshMenu() }
        self.menu = menu
        refreshMenu()

        shortcuts.onPress = { [unowned self] key in
            switch key {
            case .toggle: curtain.toggle()
            case .escape: curtain.wake()
            }
        }
        do {
            try shortcuts.install()
            try shortcuts.register(shortcut)
        } catch {
            menu.shortcutUnavailable(shortcut)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.curtain.didWake() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.curtain.screensChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.curtain.appResignedActive() }
        }

        // Debug: close at launch and open again after N seconds, for testing without a keyboard.
        if let i = args.firstIndex(of: "--close-for"), i + 1 < args.count, let seconds = Double(args[i + 1]) {
            curtain.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.curtain.wake() }
        }

        updater.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        curtain.openImmediately()
        // A downloaded update that never went in is not kept between launches.
        updater?.discardStaged()
    }

    private func refreshMenu() {
        menu?.update(options: options, keyboardAvailable: curtain.keyboardLightAvailable,
                     displayAvailable: curtain.displayDimmingAvailable)
        if let updater {
            menu?.updateUpdates(status: updater.statusText, install: updater.staged?.version ?? updater.pending?.version,
                                busy: updater.busy)
        }
        menu?.updateLoginItem(enabled: LoginItemManager.isEnabled, requiresApproval: LoginItemManager.needsApproval)
        menu?.updateSoftwareInput(allowed: InputGuard.hasAccess)
    }

    private func toggleLogin() {
        if LoginItemManager.needsApproval { LoginItemManager.openSettings(); return }
        do { try LoginItemManager.setEnabled(!LoginItemManager.isEnabled) } catch { LoginItemManager.openSettings() }
        refreshMenu()
    }

    /// `--probe`: report which controls this Mac offers, change nothing, and quit.
    private func probe() {
        let keyboard = KeyboardBacklight()
        let display = DisplayBrightness()
        print("keyboard backlight: \(keyboard.isAvailable ? "\(keyboard.levels().count) keyboard(s)" : "not available")")
        print("display brightness: \(display.isAvailable ? "\(display.levels().count) display(s)" : "not available")")
        print("screens: \(NSScreen.screens.count)")
        NSApp.terminate(nil)
    }
}
