import Foundation
import VPNCore

// Everything the controller does to the system goes through these protocols.
// Production implementations run pfctl, spawn sing-box and read interfaces;
// tests substitute scripted fakes and drive every failure path.

/// pf, restricted to Silent Route's own anchor.
public protocol PacketFilter: Sendable {
    /// Parse only (`pfctl -n`); nothing is loaded.
    func validate(_ rules: String) async throws
    /// Replace the anchor's rules atomically.
    func load(_ rules: String) async throws
    /// Empty the anchor. Never touches other anchors or the main ruleset.
    func flush() async
    /// Take a reference on pf being enabled (`pfctl -E`); returns its token.
    func enable() async throws -> String
    /// Drop our reference (`pfctl -X`). pf stays on if others hold one.
    func release(token: String) async
    /// True if the anchor currently has rules.
    func isLoaded() async -> Bool
}

/// What one start runs: sing-box's config and, when the profile has servers
/// Xray carries (`XrayConfig`), Xray's.
public struct EngineConfig: Equatable, Sendable {
    public var singBox: Data
    public var xray: Data?
    public init(singBox: Data, xray: Data? = nil) {
        self.singBox = singBox
        self.xray = xray
    }
}

/// The sing-box process, with Xray next to it when the config has one.
/// The two are one engine: known by sing-box's pid, started and stopped
/// together, and when either ends the other does too.
public protocol Engine: Sendable {
    /// `sing-box check` on a config (and Xray's own test on its part).
    func check(config: EngineConfig) async throws
    /// Start sing-box (Xray first) with this config. `onExit` is called
    /// once, from any thread, when sing-box ends.
    func launch(config: EngineConfig, onExit: @escaping @Sendable (_ pid: Int32) -> Void) async throws -> Int32
    /// SIGTERM, then SIGKILL after a grace period; returns when it is gone.
    func terminate(pid: Int32) async
    func isRunning(pid: Int32) async -> Bool
    /// sing-box has finished starting: its API answers, which it opens last.
    func isReady() async -> Bool
    /// Point a selector at one of its members (clash API).
    func select(_ selector: String, member: String) async throws
    /// Round trip of a test request through one outbound, in milliseconds;
    /// nil if it does not answer (or the API itself is unreachable).
    func delay(_ tag: String) async -> Int?
    /// Close every connection and every session with a server (clash API
    /// `DELETE /connections`, sing-box's network reset): a QUIC server's
    /// next packets go into a new session with a fresh handshake.
    func resetConnections() async
}

public protocol NetworkInspector: Sendable {
    /// The TUN interface sing-box created, if it exists.
    func tunInterface() async -> String?
    /// The network under the tunnel: its interface, address and router, as
    /// one string to compare. nil while there is none.
    func underlay() async -> String?
    /// A description of another VPN that already owns the default route.
    func foreignTunnel() async -> String?
    /// pf blocks traffic outside our anchor: most likely another VPN's kill
    /// switch, which drops the way to our servers too.
    func foreignFirewall() async -> Bool
    /// Panic cleanup: sing-box's routes go, the default route back on a
    /// physical gateway if it still points at a dead tunnel, and the DNS
    /// cache is flushed.
    func restoreRouting() async
    /// Before sing-box starts, with no TUN of ours up: routes a sing-box
    /// killed outright left behind go (`TunnelRoutes`).
    func removeStaleTunnelRoutes() async
    /// While connected: macOS's resolver points into sing-box. With
    /// `local`, each network service gets its own interface address (where
    /// sing-box answers on port 53), so queries macOS scopes to an interface
    /// are answered too; otherwise `server` (inside the tunnel). Harmless to
    /// repeat; re-applied after network changes.
    func overrideDNS(server: String, local: Bool) async
    /// Before sing-box answers DNS on this Mac's port 53: the port must be
    /// free, and DNS coming in from anywhere but the Mac itself refused (a
    /// separate pf anchor). False if either cannot be done.
    func prepareLocalDNS() async -> Bool
    /// Lifts that refusal.
    func releaseLocalDNS() async
    /// Puts macOS's own DNS settings back (also after a crash).
    func restoreDNS() async
    /// Whether the network wants a login before anything gets through,
    /// asked through the login-page proxy (which goes direct).
    func captivePortal(via proxy: SingBoxConfig.LocalProxy) async -> Bool
}

public protocol StateStore: Sendable {
    func load() -> PersistedState?
    func save(_ state: PersistedState)
}

public protocol Clock: Sendable {
    func sleep(seconds: Double) async throws
    func now() -> Date
    /// Kernel boot time. Meant to change only across a reboot, but macOS
    /// shifts it when the clock is corrected (after sleep, by time sync).
    func bootTime() -> Date
    /// This boot's unique id (`kern.bootsessionuuid`): exact, unlike the
    /// boot time. Nil where there is none.
    func bootSession() -> String?
}

public extension Clock {
    func bootSession() -> String? { nil }
}

/// What survives a helper restart. Written on every transition.
public struct PersistedState: Codable, Equatable, Sendable {
    /// The user wants the VPN on.
    public var wantConnected: Bool
    public var enginePID: Int32?
    public var pfToken: String?
    public var bootTime: Date
    /// Absent in state written by versions before 1.2.4.
    public var bootSession: String?

    public init(wantConnected: Bool = false, enginePID: Int32? = nil, pfToken: String? = nil, bootTime: Date,
                bootSession: String? = nil) {
        self.wantConnected = wantConnected
        self.enginePID = enginePID
        self.pfToken = pfToken
        self.bootTime = bootTime
        self.bootSession = bootSession
    }

    /// Whether the Mac has restarted since this state was written.
    public func isFromAnotherBoot(bootTime now: Date, bootSession current: String?) -> Bool {
        if let mine = bootSession, let current { return mine != current }
        // Older state: by boot time, with room for the clock's corrections.
        // A real restart moves it by the whole uptime before it plus the
        // restart itself — far more than this.
        return abs(bootTime.timeIntervalSince(now)) > 10
    }
}

extension NetworkInspector {
    public func foreignFirewall() async -> Bool { false }
}

/// Said when servers do not answer while another firewall blocks the way.
public enum ForeignFirewall {
    public static let hint = "another firewall on this Mac (pf) blocks the way — most likely another VPN's kill switch; turn that VPN off first"
}
