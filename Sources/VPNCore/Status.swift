import Foundation

/// The helper's state as the app and CLI see it.
public enum VPNPhase: String, Codable, Sendable {
    case off, connecting, connected, reconnecting, stopping
}

public struct VPNStatus: Codable, Equatable, Sendable {
    public var phase: VPNPhase
    /// When the current connection came up; a reconnect starts it anew.
    public var connectedSince: Date?
    /// When the VPN was turned on; reconnects and profile switches keep it.
    public var sessionSince: Date?
    /// pf is blocking everything that bypasses sing-box.
    public var killSwitchOn: Bool
    public var lastError: String?
    public var reconnectAttempts: Int
    /// While connected: whether each server answers…
    public var servers: [ServerState]
    /// …and where each route's traffic goes right now.
    public var routes: [RouteState]
    /// Reconnecting on a Wi-Fi that wants a login (a hotel, a café): the
    /// owner's app offers its login page; everything else stays blocked.
    public var captivePortal: Bool
    /// Connected, and the servers not checked yet: the VPN turns on without
    /// waiting for them; until the first check, where traffic gets out is
    /// not known.
    public var checkingServers: Bool

    public init(phase: VPNPhase, connectedSince: Date? = nil, sessionSince: Date? = nil, killSwitchOn: Bool = false,
                lastError: String? = nil, reconnectAttempts: Int = 0,
                servers: [ServerState] = [], routes: [RouteState] = [], captivePortal: Bool = false,
                checkingServers: Bool = false) {
        self.checkingServers = checkingServers
        self.captivePortal = captivePortal
        self.servers = servers
        self.routes = routes
        self.phase = phase
        self.connectedSince = connectedSince
        self.sessionSince = sessionSince
        self.killSwitchOn = killSwitchOn
        self.lastError = lastError
        self.reconnectAttempts = reconnectAttempts
    }
}

extension VPNStatus {
    /// From a helper older than the field: not checking.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(phase: try c.decode(VPNPhase.self, forKey: .phase),
                  connectedSince: try c.decodeIfPresent(Date.self, forKey: .connectedSince),
                  sessionSince: try c.decodeIfPresent(Date.self, forKey: .sessionSince),
                  killSwitchOn: try c.decode(Bool.self, forKey: .killSwitchOn),
                  lastError: try c.decodeIfPresent(String.self, forKey: .lastError),
                  reconnectAttempts: try c.decode(Int.self, forKey: .reconnectAttempts),
                  servers: try c.decode([ServerState].self, forKey: .servers),
                  routes: try c.decode([RouteState].self, forKey: .routes),
                  captivePortal: try c.decode(Bool.self, forKey: .captivePortal),
                  checkingServers: try c.decodeIfPresent(Bool.self, forKey: .checkingServers) ?? false)
    }

    /// Connected, and some route's first server is not carrying its
    /// traffic: a backup server is, or it goes direct or is blocked.
    public var routesOffTheirFirstServer: [RouteState] {
        guard phase == .connected, !checkingServers else { return [] }
        return routes.filter { r in r.first.map { r.via != .server($0) } ?? false }
    }
}

public struct ServerState: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    /// Round trip of the last check through this server; nil = not answering.
    public var latencyMs: Int?

    public init(id: UUID, latencyMs: Int?) {
        self.id = id
        self.latencyMs = latencyMs
    }
}

public struct RouteState: Codable, Equatable, Sendable, Identifiable {
    public enum Via: Codable, Equatable, Sendable {
        /// Through this server of the route's list.
        case server(UUID)
        /// No server in the list answers; kill switch off.
        case direct
        /// No server in the list answers; kill switch on.
        case blocked
    }

    public var id: UUID
    public var via: Via
    /// The first server of the route's list: the one meant to carry it.
    /// Nil from a helper older than the field.
    public var first: UUID?

    public init(id: UUID, via: Via, first: UUID? = nil) {
        self.id = id
        self.via = via
        self.first = first
    }
}

/// One VPN session's log, as the app lists it.
public struct LogSession: Codable, Equatable, Sendable, Identifiable {
    /// The file name; also how the app asks for its text.
    public var id: String
    public var started: Date
    /// Nil while the session is still going.
    public var ended: Date?
    /// It ended without saying so (the Mac lost power, or the helper
    /// stopped): `ended` is when its file was last written.
    public var interrupted: Bool
    public var profile: String
    public var bytes: Int

    public init(id: String, started: Date, ended: Date?, interrupted: Bool = false, profile: String, bytes: Int) {
        self.id = id
        self.started = started
        self.ended = ended
        self.interrupted = interrupted
        self.profile = profile
        self.bytes = bytes
    }
}
