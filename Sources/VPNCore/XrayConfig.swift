import Foundation

/// Xray, next to sing-box, for the servers sing-box cannot reach: VLESS
/// Reality as Xray (the protocol's own implementation) speaks it — the
/// post-quantum key exchange and signature, the spider path. sing-box's
/// Reality (1.13) fails the handshake with such servers ("reality
/// verification failed").
///
/// sing-box stays the engine: the TUN, DNS, the routes, the kill switch,
/// the server checks. Each server Xray carries is, to sing-box, a SOCKS
/// proxy on 127.0.0.1 (one per server, with a fresh password per start),
/// and Xray reaches the server itself back through sing-box: its own
/// connections go to a SOCKS port of sing-box's that sends them direct
/// (`SingBoxConfig.xrayDialTag`). So Xray never touches the network:
/// sing-box resolves the server's name, binds to the physical interface
/// and follows the Mac from one network to another, as for every other
/// server, and pf's kill switch sees only sing-box going out.
///
///     app → TUN → sing-box ─socks→ Xray ─socks→ sing-box (direct) → server
///
/// Pure, like the rest of VPNCore: the ports and passwords come in `Link`.
public enum XrayConfig {
    /// Whether Xray carries this server: VLESS with Reality, over TCP or
    /// gRPC, the transports Xray's Reality has. Not with sing-box's
    /// multiplexing, which Xray does not speak: such a server stays with
    /// sing-box, as before.
    public static func carries(_ t: Tunnel) -> Bool {
        guard case .vless(let v) = t.proto, v.tls?.reality != nil, t.multiplex == nil else { return false }
        switch v.transport {
        case .tcp, .grpc: return true
        case .ws, .httpUpgrade, .http: return false
        }
    }

    /// The profile's servers Xray carries.
    public static func tunnels(of profile: Profile) -> [Tunnel] { profile.tunnels.filter(carries) }

    /// What sing-box and Xray know of each other for one start.
    public struct Link: Equatable, Sendable {
        /// sing-box's port that Xray reaches the servers through.
        public var dial: SingBoxConfig.LocalProxy
        /// Xray's ports, one per server it carries, all with this user name
        /// and password.
        public var ports: [UUID: UInt16]
        public var username: String
        public var password: String

        public init(dial: SingBoxConfig.LocalProxy, ports: [UUID: UInt16], username: String, password: String) {
            self.dial = dial
            self.ports = ports
            self.username = username
            self.password = password
        }

        /// Ports for nothing to listen on: to check that a profile makes a
        /// config before it is started.
        public static func placeholder(for tunnels: [Tunnel]) -> Link {
            var ports: [UUID: UInt16] = [:]
            for (i, t) in tunnels.enumerated() { ports[t.id] = UInt16(clamping: 40001 + i) }
            return Link(dial: .init(port: 40000, username: "xray", password: "-"), ports: ports, username: "xray", password: "-")
        }
    }

    /// The tag of a server's inbound in Xray; its outbound has the tunnel's
    /// own tag (`SingBoxConfig.tag`).
    static func inboundTag(_ id: UUID) -> String { "in-" + SingBoxConfig.tag(id) }
    static let dialTag = "sing-box"
    static let blockTag = "block"

    /// sing-box's log levels, as Xray names them.
    static func level(_ singBox: String) -> String {
        switch singBox {
        case "trace", "debug": "debug"
        case "info": "info"
        case "error", "fatal", "panic": "error"
        default: "warning"
        }
    }

    /// Xray's config for these servers; nil when there are none.
    public static func generate(_ tunnels: [Tunnel], link: Link, logLevel: String = "warn") throws(SingBoxConfig.Failure) -> JSON? {
        guard !tunnels.isEmpty else { return nil }
        var inbounds: [JSON] = []
        // What matches no rule goes nowhere: the first outbound is Xray's
        // default.
        var outbounds: [JSON] = [["tag": .string(blockTag), "protocol": "blackhole"]]
        var rules: [JSON] = []
        for t in tunnels {
            guard carries(t) else { throw .badEnvironment("Xray does not carry \(t.name)") }
            guard let port = link.ports[t.id] else { throw .badEnvironment("no local port for Xray") }
            let tag = SingBoxConfig.tag(t.id)
            inbounds.append([
                "tag": .string(inboundTag(t.id)), "protocol": "socks",
                "listen": "127.0.0.1", "port": .int(Int(port)),
                "settings": [
                    "auth": "password",
                    "accounts": [["user": .string(link.username), "pass": .string(link.password)]],
                    "udp": true, "ip": "127.0.0.1",
                ],
            ])
            outbounds.append(outbound(t, tag: tag))
            rules.append(["type": "field", "inboundTag": [.string(inboundTag(t.id))], "outboundTag": .string(tag)])
        }
        outbounds.append([
            "tag": .string(dialTag), "protocol": "socks",
            "settings": ["servers": [[
                "address": "127.0.0.1", "port": .int(Int(link.dial.port)),
                "users": [["user": .string(link.dial.username), "pass": .string(link.dial.password)]],
            ]]],
        ])
        return [
            "log": ["loglevel": .string(level(logLevel)), "access": "none", "dnsLog": false],
            "inbounds": .array(inbounds),
            "outbounds": .array(outbounds),
            // AsIs: names go on as names, to sing-box, which resolves them
            // outside every tunnel. Xray asks no DNS server of its own.
            "routing": ["domainStrategy": "AsIs", "rules": .array(rules)],
        ]
    }

    /// One server as Xray's VLESS outbound, connecting through sing-box.
    static func outbound(_ t: Tunnel, tag: String) -> JSON {
        guard case .vless(let v) = t.proto, let tls = v.tls, let r = tls.reality else { return [:] }
        var reality: [String: JSON] = [
            "serverName": .string(tls.serverName ?? t.server.host),
            // Reality needs a browser's handshake to hide in.
            "fingerprint": .string(tls.fingerprint ?? "chrome"),
            "publicKey": .string(r.publicKey),
            "shortId": .string(r.shortID),
        ]
        if let s = r.spiderX { reality["spiderX"] = .string(s) }
        if let k = r.mldsa65Verify { reality["mldsa65Verify"] = .string(k) }
        var stream: [String: JSON] = [
            "security": "reality",
            "realitySettings": .object(reality),
            "sockopt": ["dialerProxy": .string(dialTag)],
        ]
        switch v.transport {
        case .grpc(let name):
            stream["network"] = "grpc"
            stream["grpcSettings"] = ["serviceName": .string(name)]
        default:
            stream["network"] = "raw"
        }
        return [
            "tag": .string(tag), "protocol": "vless",
            "settings": ["vnext": [[
                "address": .string(t.server.host), "port": .int(Int(t.server.port)),
                "users": [["id": .string(v.uuid.uuidString.lowercased()), "encryption": "none",
                           "flow": .string(v.flow ?? "")]],
            ]]],
            "streamSettings": .object(stream),
        ]
    }
}
