import AppKit
import SwiftUI

/// The app's own settings, kept in UserDefaults. Profiles (everything about
/// the network) live in the helper; these are only about the app.
public enum Preferences {
    public static let appearanceKey = "appearance"
    public static let quitKey = "quitBehavior"
    public static let checkUpdatesKey = "checkForUpdates"
    public static let notificationsKey = "notifications"
    public static let sessionCounterKey = "sessionCounter"
    public static let logsInBackupsKey = "logsInBackups"
    public static let logsIndexedKey = "logsIndexed"
    public static let dockIconKey = "dockIcon"

    public enum Appearance: String, CaseIterable, Identifiable, Sendable {
        case system, light, dark
        public var id: Self { self }
        var title: String {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    /// What quitting the app does to the VPN.
    public enum Quit: String, CaseIterable, Identifiable, Sendable {
        /// Turn the VPN off and leave the network as it was (asks first).
        case disconnect
        /// The helper keeps the VPN running without the app.
        case keepRunning
        public var id: Self { self }
    }

    /// When the app has a Dock icon. macOS shows a menu bar menu over
    /// another app's full-screen window on a second display only for an
    /// app without one — so "while a window is open" is the choice for
    /// that, "always" the usual Mac app.
    public enum DockIcon: String, CaseIterable, Identifiable, Sendable {
        case always
        case whileWindowOpen
        public var id: Self { self }
    }

    @MainActor public static var dockIcon: DockIcon {
        UserDefaults.standard.string(forKey: dockIconKey).flatMap(DockIcon.init) ?? .always
    }

    /// Which events become macOS notifications.
    public enum Notifications: String, CaseIterable, Identifiable, Sendable {
        /// A route moves to a backup server, goes direct, is blocked, or
        /// comes back.
        case routes
        /// The above, plus connecting, disconnecting and losing the
        /// connection.
        case all
        public var id: Self { self }
    }

    /// What the uptime and "this session" traffic count from. They go
    /// together.
    public enum SessionCounter: String, CaseIterable, Identifiable, Sendable {
        /// Start again whenever the VPN reconnects.
        case connection
        /// From turning the VPN on to turning it off, across reconnects.
        case session
        public var id: Self { self }
    }

    @MainActor public static var sessionCounter: SessionCounter {
        UserDefaults.standard.string(forKey: sessionCounterKey).flatMap(SessionCounter.init) ?? .connection
    }

    /// Session logs in Time Machine backups, and in Spotlight. Both off by
    /// default: a log names sites and servers.
    @MainActor public static var logsInBackups: Bool { UserDefaults.standard.bool(forKey: logsInBackupsKey) }
    @MainActor public static var logsIndexed: Bool { UserDefaults.standard.bool(forKey: logsIndexedKey) }

    @MainActor public static func applyLogFolderSettings() {
        #if !SR_DEMO
        // The log folder is the real app's: the UI demo leaves it alone.
        LogStore.currentUser.apply(includeInBackups: logsInBackups, indexable: logsIndexed)
        #endif
    }

    @MainActor public static var notifications: Notifications {
        UserDefaults.standard.string(forKey: notificationsKey).flatMap(Notifications.init) ?? .routes
    }

    @MainActor public static var appearance: Appearance {
        UserDefaults.standard.string(forKey: appearanceKey).flatMap(Appearance.init) ?? .system
    }

    @MainActor public static var quit: Quit {
        UserDefaults.standard.string(forKey: quitKey).flatMap(Quit.init) ?? .disconnect
    }

    @MainActor public static var checkForUpdates: Bool {
        UserDefaults.standard.object(forKey: checkUpdatesKey) as? Bool ?? true
    }

    public static let updateIntervalKey = "updateCheckHours"
    /// How often updates are looked for, in hours. GitHub allows 60 such
    /// requests an hour per address, shared by everyone behind it (a VPN
    /// server, an office): no choice comes near that.
    public static let updateIntervals = [2, 6, 12, 24, 36, 48]
    public static let defaultUpdateInterval = 6

    @MainActor public static var updateCheckHours: Int {
        let h = UserDefaults.standard.integer(forKey: updateIntervalKey)
        return updateIntervals.contains(h) ? h : defaultUpdateInterval
    }

    /// Applies the chosen theme to every window, the menu bar panel included.
    @MainActor public static func applyAppearance(_ a: Appearance = appearance) {
        switch a {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
