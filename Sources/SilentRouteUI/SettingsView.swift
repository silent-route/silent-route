import ServiceManagement
import SwiftUI
import VPNCore

/// App settings (⌘,). Profiles hold everything about the network; this is
/// only about the app itself.
public struct SettingsView: View {
    let model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var confirmUninstall = false
    @State private var keepProfiles = true
    @AppStorage(Preferences.appearanceKey) private var appearance = Preferences.Appearance.system
    @AppStorage(Preferences.quitKey) private var quit = Preferences.Quit.disconnect
    @AppStorage(Preferences.dockIconKey) private var dockIcon = Preferences.DockIcon.always
    @AppStorage(Preferences.checkUpdatesKey) private var checkUpdates = true
    @AppStorage(Preferences.updateIntervalKey) private var updateHours = Preferences.defaultUpdateInterval
    @AppStorage(Preferences.notificationsKey) private var notifications = Preferences.Notifications.routes
    @AppStorage(Preferences.sessionCounterKey) private var sessionCounter = Preferences.SessionCounter.connection
    @AppStorage(Preferences.logsInBackupsKey) private var logsInBackups = false
    @AppStorage(Preferences.logsIndexedKey) private var logsIndexed = false
    @State private var deleteLogs = true
    /// The number being typed; sent once it settles.
    @State private var keptDraft = SessionLogFormat.defaultKept
    /// A smaller number that would delete logs, waiting for a yes.
    @State private var keptConfirm: (kept: Int, deleted: Int)?
    private let updater = Updater.shared

    public init(model: AppModel) { self.model = model }

    /// The pane last viewed comes back next time (Apple's guidelines).
    @AppStorage("settingsPane") private var pane: Pane = .general

    /// The panes, as tabs in the window's toolbar.
    enum Pane: String, CaseIterable, Identifiable, Sendable {
        case general, notifications, updates, advanced
        var id: Self { self }
        var title: String {
            switch self {
            case .general: "General"
            case .notifications: "Notifications"
            case .updates: "Updates"
            case .advanced: "Advanced"
            }
        }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .notifications: "bell"
            case .updates: "arrow.down.circle"
            case .advanced: "wrench.and.screwdriver"
            }
        }
    }

    public var body: some View {
        // The Mac's settings window: a toolbar of panes that always shows
        // the one open, and a window title that names it.
        TabView(selection: $pane) {
            ForEach(Pane.allCases) { p in
                Group {
                    switch p {
                    case .general: general
                    case .notifications: notificationsTab
                    case .updates: updatesTab
                    case .advanced: advanced
                    }
                }
                .tabItem { Label(p.title, systemImage: p.symbol) }
                .tag(p)
            }
        }
        .frame(width: 600, height: 480)
        .sheet(isPresented: $confirmUninstall) { uninstallSheet }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    /// One section's page: a grouped form that scrolls when it has to.
    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form { content() }
            .formStyle(.grouped)
    }

    private var general: some View {
        page {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Preferences.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, a in Preferences.applyAppearance(a) }
            }
            Section {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLogin(on) }
                Text("Silent Route appears in the menu bar. The VPN does not turn on by itself — only you turn it on.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section("Show in Dock") {
                Picker("Show in Dock", selection: $dockIcon) {
                    Text("Always").tag(Preferences.DockIcon.always)
                    Text("While a window is open").tag(Preferences.DockIcon.whileWindowOpen)
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                Text("With a Dock icon, macOS doesn't show the menu bar menu over another app's full-screen window on a second display. Without one, it opens everywhere.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Connection Time and Traffic") {
                Picker("Connection Time and Traffic", selection: $sessionCounter) {
                    Text("Start again after a reconnect").tag(Preferences.SessionCounter.connection)
                    Text("Count from turning the VPN on").tag(Preferences.SessionCounter.session)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(sessionCounter == .connection
                     ? "The time, the traffic and Monitor's chart count the current connection."
                     : "The time, the traffic and Monitor's chart count the whole session, across reconnects and profile switches, until you turn the VPN off.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Keyboard Shortcuts") {
                ForEach(ShortcutAction.allCases) { ShortcutRecorder($0) }
                Text("For the profile shown in the window. Click a shortcut, then type a new one: Esc keeps it as it is, Delete removes it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("When Silent Route Quits") {
                Picker("When Silent Route Quits", selection: $quit) {
                    Text("Turn the VPN off").tag(Preferences.Quit.disconnect)
                    Text("Keep the VPN running").tag(Preferences.Quit.keepRunning)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(quit == .disconnect
                     ? "Quitting asks first, then turns the VPN off and leaves the network as it was. Closing the window does not quit."
                     : "The VPN keeps running in the background without the app. Open Silent Route again to see it or turn it off.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var notificationsTab: some View {
        page {
            Section("Notify About") {
                Picker("Notify About", selection: $notifications) {
                    Text("Route changes only").tag(Preferences.Notifications.routes)
                    Text("All events").tag(Preferences.Notifications.all)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(notifications == .routes
                     ? "When a route switches to a backup server, goes direct, is blocked, or comes back."
                     : "Route changes, plus connecting, disconnecting and losing the connection.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button("Open Notification Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Text("Whether banners appear and make a sound is set in System Settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var updatesTab: some View {
        page { updatesSection }
    }

    /// How many sessions are kept: typed or stepped, sent a moment after
    /// the last change. Fewer than there are asks first: the rest are deleted.
    @ViewBuilder
    private var keptSessionsField: some View {
        let range = SessionLogFormat.keptRange
        LabeledContent("Sessions to keep") {
            HStack(spacing: 4) {
                TextField("Sessions to keep", value: $keptDraft, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Stepper("Sessions to keep", value: $keptDraft, in: range)
                    .labelsHidden()
            }
        }
        .disabled(model.helper != .ready)
        .onAppear { keptDraft = model.keptSessions }
        .onChange(of: model.keptSessions) { _, n in keptDraft = n }
        .task(id: keptDraft) {
            let n = min(max(keptDraft, range.lowerBound), range.upperBound)
            guard n == keptDraft else { keptDraft = n; return }
            guard n != model.keptSessions else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let have = await Task.detached { LogStore.currentUser.sessions().count }.value
            if have > n {
                keptConfirm = (n, have - n)
            } else {
                await model.setKeptSessions(n)
            }
        }
        .confirmationDialog(keptConfirm.map { $0.kept == 0 ? "Turn session logs off?" : "Keep only the last \($0.kept)?" } ?? "",
                            isPresented: Binding(get: { keptConfirm != nil }, set: { if !$0 { keptConfirm = nil } })) {
            if let c = keptConfirm {
                Button(c.deleted == 1 ? "Delete 1 Log" : "Delete \(c.deleted) Logs", role: .destructive) {
                    keptConfirm = nil
                    Task { await model.setKeptSessions(c.kept) }
                }
            }
            Button("Cancel", role: .cancel) {
                keptConfirm = nil
                keptDraft = model.keptSessions
            }
        } message: {
            if let c = keptConfirm {
                Text(c.deleted == 1 ? "1 older session log will be deleted." : "\(c.deleted) older session logs will be deleted.")
            }
        }
        Text("The running session counts, and older ones are deleted. 0 turns session logs off. A log takes at most 4 MB.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var advanced: some View {
        page {
            Section("Helper") {
                LabeledContent("Helper version", value: model.helperVersion ?? "—")
                LabeledContent("App build", value: AppModel.appVersion ?? "—")
                if model.helperOutdated {
                    Button("Update Helper…") { Task { await model.installHelper() } }.disabled(model.busy)
                }
            }
            Section("Session Logs") {
                Toggle("Log every connection", isOn: Binding(get: { model.detailedLogs },
                                                             set: { on in Task { await model.setDetailedLogs(on) } }))
                    .disabled(model.helper != .ready)
                Text("Logs each connection — which app, which site, through which route and server — to track a problem down. Takes effect from the next session (the next time the VPN is turned on). Such logs grow faster and name every site you open; they stay readable only by you.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                keptSessionsField
                Toggle("Include logs in Time Machine backups", isOn: $logsInBackups)
                    .onChange(of: logsInBackups) { _, _ in Preferences.applyLogFolderSettings() }
                Toggle("Let Spotlight index logs", isOn: $logsIndexed)
                    .onChange(of: logsIndexed) { _, _ in Preferences.applyLogFolderSettings() }
                Text("Logs are kept in ~/Library/Logs/Silent Route, readable only by you. They can name the sites you open and your servers, so by default they are left out of backups and out of Spotlight search.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button("Uninstall Silent Route…", role: .destructive) { confirmUninstall = true }
                    .foregroundStyle(.red)
                    .disabled(model.busy)
                Text("Removes everything: the helper, profiles, logs, settings and the app itself. macOS asks for an administrator password. Without the app: run “Uninstall Silent Route.command” in /Library/Application Support/Silent Route.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("About") {
                Text("Silent Route is free software under the GNU GPL v3. It runs sing-box (GPL-3.0-or-later, by nekohasekai and contributors), an independent project that is not affiliated with Silent Route. Address and site lists are downloaded on first use from the sing-box project’s public rule-sets.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let page = updater.releasesPage {
                    Link("Releases and source code", destination: page).font(.callout)
                }
            }
        }
    }

    @ViewBuilder
    private var updatesSection: some View {
        Section {
            LabeledContent("Version", value: updater.currentVersion)
            if updater.repository == nil {
                Text("This build has no update source. Download new versions from the project’s Releases page.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle("Check for updates automatically", isOn: $checkUpdates)
                    .onChange(of: checkUpdates) { _, _ in updater.startAutomaticChecks() }
                Picker("Check every", selection: $updateHours) {
                    ForEach(Preferences.updateIntervals, id: \.self) { h in Text("\(h) hours").tag(h) }
                }
                .disabled(!checkUpdates)
                .onChange(of: updateHours) { _, _ in updater.startAutomaticChecks() }
                Text(checkUpdates
                     ? "A new version is offered in the menu bar."
                     : "Silent Route does not look for updates by itself and does not offer them in the menu bar. Check Now still looks.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    switch updater.state {
                    case .idle: EmptyView()
                    case .checking: ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary)
                    case .upToDate: Label("Silent Route is up to date", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    case .available(let r): Label("Version \(r.version) is available", systemImage: "arrow.down.circle.fill").foregroundStyle(.blue)
                    case .installing(let step): ProgressView().controlSize(.small); Text(step).foregroundStyle(.secondary)
                    case .failed(let why): Text(why).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if let r = updater.available {
                        Link("What’s New", destination: r.page)
                    }
                    // Always there: a result found earlier may be out of date.
                    Button("Check Now") { Task { await updater.check() } }
                        .disabled(updater.state == .checking || { if case .installing = updater.state { true } else { false } }())
                    if updater.available != nil {
                        Button("Install and Relaunch") { Task { await updater.install() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .font(.callout)
                Text("Updates come from the project’s GitHub releases. Profiles are kept. macOS asks for an administrator password to update the helper; with the VPN on, traffic outside it stays blocked until the VPN is back.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var uninstallSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Uninstall Silent Route?", systemImage: "trash").font(.title3.weight(.semibold))
            Text("The VPN turns off, all blocking is lifted and the network goes back to normal. The helper, all profiles (servers and routes) and settings are deleted, and the app moves to the Trash.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Keep a copy of each user's profiles in their home folder", isOn: $keepProfiles)
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Delete session logs", isOn: $deleteLogs)
                Text("The logs in ~/Library/Logs/Silent Route of every user of this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
            HStack {
                Spacer()
                Button("Cancel") { confirmUninstall = false }.keyboardShortcut(.cancelAction)
                Button("Uninstall", role: .destructive) {
                    confirmUninstall = false
                    Task { await model.uninstallEverything(keepProfiles: keepProfiles, keepLogs: !deleteLogs) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
