import AppKit
import Observation
import SilentRouteUI
import SwiftUI

// The app: a normal window plus a menu bar control. The VPN itself lives in
// the root helper, so a crash of the app never touches the connection.
// Quitting turns the VPN off (after asking) unless Settings say to keep it
// running.
//
// The window is AppKit-owned (SwiftUI inside), so the menu bar item can
// open it at any time. The item itself is in an agent app of ours, Silent
// Route Menu (MenuLink.swift): with no Dock icon, its menu opens over other
// apps' full-screen windows too, while this app keeps its Dock icon.

@main
struct SilentRouteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            SettingsView(model: delegate.model)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { delegate.checkForUpdates() }
            }
            // File: what the toolbar's Add and Export do.
            CommandGroup(replacing: .newItem) {
                Button("New Profile") { delegate.command(.newProfile) }
                    .keyboardShortcut("n")
                Button("Import Profile…") { delegate.command(.importProfile) }
                    .keyboardShortcut("o")
            }
            // After Close, as in Apple's File menus: Save, Revert, Export.
            CommandGroup(replacing: .saveItem) {
                ProfileEditCommands(model: delegate.model) { delegate.command($0) }
                Divider()
                Button("Export Profile…") { delegate.command(.exportProfile) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                DeleteProfileCommand()
            }
            // View: the sidebar's pages.
            CommandGroup(before: .sidebar) {
                Button("Monitor") { delegate.command(.showMonitor) }
                    .keyboardShortcut("1")
                Button("Logs") { delegate.command(.showLogs) }
                    .keyboardShortcut("2")
                Button("Active Profile") { delegate.command(.showActiveProfile) }
                    .keyboardShortcut("3")
                Divider()
            }
            CommandMenu("VPN") {
                VPNMenu(model: delegate.model)
            }
            #if SR_DEMO
            CommandMenu("Demo") {
                ForEach(DemoScenario.allCases, id: \.self) { s in
                    Button(s.rawValue) { Task { await delegate.demo.set(s); await delegate.model.refresh() } }
                }
            }
            #endif
            CommandGroup(before: .windowList) {
                Button("Silent Route") { delegate.showMainWindow() }
                    .keyboardShortcut("0")
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("Silent Route Help") { delegate.openHelp() }
            }
        }
    }
}

/// File › Delete Profile… (⌘⌫), as Finder's Move to Trash: for the
/// profile selected in the sidebar while the sidebar has the focus; off
/// otherwise, so a text field keeps ⌘⌫ for itself.
private struct DeleteProfileCommand: View {
    @FocusedValue(\.deleteProfile) private var delete

    var body: some View {
        Button("Delete Profile…") { delete?() }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(delete == nil)
    }
}

/// The VPN menu: the switch, with a label that says what it will do.
private struct VPNMenu: View {
    let model: AppModel

    var body: some View {
        Button(model.isOn ? "Turn VPN Off" : "Turn VPN On") {
            let on = !model.isOn
            Task { await model.setOn(on) }
        }
        .keyboardShortcut("t", modifiers: [.command, .shift])
        .disabled(!model.switchEnabled || model.busy || model.status.phase == .stopping)
        Divider()
        Button("Emergency Restore…") { AppDelegate.shared?.confirmEmergencyRestore() }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .disabled(!model.canTurnOff)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?
    #if SR_DEMO
    /// The UI demo build: a helper in memory instead of the real one.
    let demo = DemoHelper()
    lazy var model = AppModel(backend: DemoBackend(helper: demo))
    #else
    let model = AppModel(backend: XPCBackend())
    #endif
    private var menuAgent: MenuAgentHost?
    private var mainWindow: NSWindow?
    private var updateWindow: NSWindow?
    private var launchedAtLogin = false
    private var ready = false
    private var pendingOpens: [URL] = []
    private var quitting = false

    /// A menu command for the main window: shown first, so it is there to act.
    func command(_ c: WindowCommand) {
        let fresh = mainWindow == nil
        showMainWindow()
        // A window made just now carries it out once its view has appeared.
        c.post(waitingForWindow: fresh)
    }

    func openHelp() {
        if let url = Updater.shared.helpPage { NSWorkspace.shared.open(url) }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // Only valid while the launch event is being handled.
        launchedAtLogin = Self.launchedAsLoginItem
        Preferences.applyAppearance()
        Preferences.applyLogFolderSettings()
        // Before anything shows: no Dock icon blinking in and out at login
        // when it is to show only with a window.
        updateDockIcon(launching: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.startPolling()
        let agent = MenuAgentHost(model: model) { [weak self] in self?.perform($0) }
        menuAgent = agent
        agent.start()
        // Started at login: stay in the menu bar, no window.
        if !launchedAtLogin { showMainWindow() }
        updateDockIcon()
        watchDockIcon()
        ready = true
        flushPendingOpens()
        Updater.shared.beforeInstall = { [model] in await model.resolveAllUnsaved(.update) }
        Updater.shared.startAutomaticChecks()
        watchUpdates()
        watchUnsaved()
        finishSelfUpdate()
    }

    /// Closing the window keeps the app (and its menu bar icon) running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon brings the window back: the update window
    /// while an update runs (other windows may cover it), else the main one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let w = updateWindow, w.isVisible {
            w.makeKeyAndOrderFront(nil)
        } else {
            showMainWindow()
        }
        return true
    }

    // MARK: Quitting

    /// Unsaved profile changes are saved or discarded first, as the user
    /// chooses — also at logout, as any Mac app with unsaved work asks.
    /// Then, by default, quitting turns the VPN off, after asking. Logout
    /// and shutdown don't ask that; relaunching into an update leaves it as
    /// it is (the new version reconnects behind the kill switch, and the
    /// update asked about unsaved changes before it replaced anything).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting || Updater.shared.relaunching { return .terminateNow }
        guard !model.unsavedProfiles.isEmpty || vpnNeedsTurningOff else { return .terminateNow }
        // Only readable while the quit event is being handled.
        let systemQuit = Self.isSystemQuit
        let reply = OneShot { [weak self] quit in
            // Not quitting after all: neither is a logout this was part of.
            if !quit { self?.menuAgent?.quitCancelled() }
            sender.reply(toApplicationShouldTerminate: quit)
        }
        Task {
            menuAgent?.closeMenu()
            guard await model.resolveAllUnsaved(.quit) else {
                // A save that failed says why in the window.
                if !model.unsavedProfiles.isEmpty { showMainWindow() }
                reply.fire(false)
                return
            }
            guard vpnNeedsTurningOff else { return reply.fire(true) }
            if !systemQuit {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Quit Silent Route?"
                alert.informativeText = "The VPN turns off and the network goes back to normal.\n\nTo keep the VPN running without the app, change this in Settings."
                alert.addButton(withTitle: "Disconnect and Quit")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return reply.fire(false) }
            }
            quitting = true
            // Wait for the helper, but never hang the quit on it.
            Task {
                try? await Task.sleep(for: .seconds(10))
                reply.fire(true)
            }
            await model.setOn(false)
            reply.fire(true)
        }
        return .terminateLater
    }

    /// Quitting turns the VPN off (Settings), and there is something to turn off.
    private var vpnNeedsTurningOff: Bool {
        guard Preferences.quit != .keepRunning, model.canTurnOff else { return false }
        let s = model.status
        return s.phase != .off || s.killSwitchOn
    }

    /// Logout, restart or shutdown asked the app to quit.
    static var isSystemQuit: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent,
              e.eventClass == kCoreEventClass, e.eventID == kAEQuitApplication else { return false }
        return e.attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }

    // MARK: Main window

    static let defaultWidth: CGFloat = 1040

    func showMainWindow() {
        menuAgent?.closeMenu()
        if mainWindow == nil {
            let host = NSHostingController(rootView: MainWindow(model: model).frame(minWidth: 780, minHeight: 540))
            host.sceneBridgingOptions = [.toolbars, .title]
            let w = NSWindow(contentViewController: host)
            w.title = "Silent Route"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.setContentSize(NSSize(width: Self.defaultWidth, height: 680))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("SilentRouteMain")
            if !w.setFrameUsingName("SilentRouteMain") {
                w.center()
            } else if w.contentRect(forFrameRect: w.frame).width == 1000 {
                // Still the earlier default size (never resized): the new
                // default, a little wider, about the same centre.
                var f = w.frame
                f.origin.x -= (Self.defaultWidth - 1000) / 2
                f.size.width += Self.defaultWidth - 1000
                w.setFrame(f, display: false)
            }
            mainWindow = w
            w.isDocumentEdited = !model.drafts.isEmpty
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        updateDockIcon()
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Dock icon

    /// Always, or while one of the app's windows is open
    /// (`Preferences.DockIcon`). Only about the Dock: the menu bar item is
    /// the agent's (MenuLink.swift) and opens over full-screen apps either way.
    private func updateDockIcon(launching: Bool = false) {
        // Hidden (⌘H), the app's windows are not visible but still open.
        guard !NSApp.isHidden else { return }
        // At launch there is no window yet: the main one is on its way,
        // unless started at login.
        let windowOpen = launching ? !launchedAtLogin
            : NSApp.windows.contains { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
        let want: NSApplication.ActivationPolicy = Preferences.dockIcon == .always || windowOpen ? .regular : .accessory
        guard NSApp.activationPolicy() != want else { return }
        NSApp.setActivationPolicy(want)
    }

    private func watchDockIcon() {
        let nc = NotificationCenter.default
        // A window that closes, or an alert or the update window that goes
        // (ordered out, which posts no close), is still visible when it
        // says so: looked at once it is gone.
        for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.updateDockIcon() }
            }
        }
        // Settings and the other windows that open by themselves.
        nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDockIcon() }
        }
        nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDockIcon() }
        }
    }

    /// The window's close button shows a dot while any profile has unsaved
    /// changes, as a document window's does.
    private func watchUnsaved() {
        let edited = withObservationTracking {
            !model.drafts.isEmpty
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchUnsaved() }
        }
        mainWindow?.isDocumentEdited = edited
    }

    // MARK: Menu bar item

    /// A click in the menu bar item's menu. The menu is the agent's, in a
    /// process of its own, so it works while this app shows an alert, and
    /// what it showed may be a moment old: what a control of the app's own
    /// would not take now is not done.
    private func perform(_ a: MenuAction) {
        guard !quitting else { return }
        // An alert is up, or a sheet: it is answered first (a modal alert
        // held the menu when it was the app's); it is brought forward.
        if let alert = NSApp.modalWindow ?? NSApp.windows.lazy.compactMap(\.attachedSheet).first {
            alert.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let changing = model.busy || [.connecting, .stopping].contains(model.status.phase)
        switch a {
        case .setOn(let on):
            guard model.switchTakesClicks else { return }
            model.setOnFromMenu(on)
        case .activate(let id):
            guard model.helper == .ready, !changing else { return }
            Task { await model.activate(id) }
        case .installHelper:
            guard !model.busy, model.helper != .ready || model.helperOutdated else { return }
            Task { await model.installHelper() }
        case .openMain: showMainWindow()
        case .emergencyRestore: confirmEmergencyRestore()
        case .quit: NSApp.terminate(nil)
        case .installUpdate:
            guard model.menuUpdate.available != nil else { return }
            Task { await Updater.shared.install() }
        case .captiveLogin:
            guard model.captivePending else { return }
            CaptiveLoginWindow.shared.show(model: model)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuAgent?.stop()
    }

    // MARK: Emergency restore and updates from the menu

    func confirmEmergencyRestore() {
        guard model.canTurnOff else { return }
        menuAgent?.closeMenu()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Emergency Restore?"
        alert.informativeText = "The VPN turns off, all blocking is lifted and routing is repaired."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await model.panic() }
    }

    func checkForUpdates() {
        Task {
            let updater = Updater.shared
            await updater.check()
            NSApp.activate(ignoringOtherApps: true)
            switch updater.state {
            case .available(let r):
                let alert = NSAlert()
                alert.messageText = "Silent Route \(r.version) is available"
                alert.informativeText = "You have \(updater.currentVersion). Profiles are kept. macOS asks for an administrator password to update the helper."
                alert.addButton(withTitle: "Install and Relaunch")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn { await updater.install() }
                if case .failed(let why) = updater.state { Self.inform(why) }
            case .upToDate:
                Self.inform("Silent Route \(updater.currentVersion) is the latest version.")
            case .failed(let why):
                Self.inform(why)
            default:
                break
            }
        }
    }

    private static func inform(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }

    /// Relaunched by the updater. The helper was updated before the
    /// relaunch, and the VPN (if it was on) is coming back by itself: the
    /// update's window stays until it is. A helper still from another
    /// version (none was installed then, or that step failed) is updated now.
    private func finishSelfUpdate() {
        let key = Updater.pendingHelperUpdateKey
        guard UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.removeObject(forKey: key)
        Task {
            // Where the helper stands now, asked rather than waited for.
            await model.refresh()
            if model.helperOutdated { await model.installHelper() }
            if [.connecting, .reconnecting].contains(model.status.phase) { Updater.shared.resuming = true }
        }
    }

    // MARK: Update window

    /// Shown while an update runs, while the VPN comes back after it, and
    /// when the helper could not be updated.
    private func watchUpdates() {
        let (wanted, phase) = withObservationTracking {
            (UpdateWindowView.wanted(Updater.shared), model.status.phase)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchUpdates() }
        }
        let updater = Updater.shared
        if updater.resuming, phase == .connected || phase == .off {
            updater.resuming = false
            return
        }
        if wanted { showUpdateWindow() } else { updateWindow?.orderOut(nil); updateDockIcon() }
    }

    private func showUpdateWindow() {
        if updateWindow == nil {
            let host = NSHostingController(rootView: UpdateWindowView(updater: .shared, model: model))
            host.sizingOptions = .preferredContentSize
            // No close button: it closes when there is nothing left to show.
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Silent Route Update"
            w.isReleasedWhenClosed = false
            w.center()
            updateWindow = w
        }
        guard updateWindow?.isVisible == false else { return }
        menuAgent?.closeMenu()
        updateWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Files from Finder

    /// A .srprofile double-clicked in Finder, or dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        pendingOpens += urls
        if ready { flushPendingOpens() }
    }

    private func flushPendingOpens() {
        guard !pendingOpens.isEmpty else { return }
        let urls = pendingOpens
        pendingOpens = []
        showMainWindow()
        Task {
            for u in urls { _ = await model.importFile(u) }
        }
    }

    static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// Runs its action once, however many times it is fired.
@MainActor
private final class OneShot {
    private var action: ((Bool) -> Void)?
    init(_ action: @escaping (Bool) -> Void) { self.action = action }
    func fire(_ value: Bool) {
        action?(value)
        action = nil
    }
}
