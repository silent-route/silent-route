import Foundation

/// A server back as a share link: the form other clients read, whatever
/// way the server was added (a link, or field by field). `LinkParser`
/// reads it back to the same server.
///
/// Only how to reach the server goes in. This client's own choices for it
/// — multiplexing, TLS fragmentation, UDP through a SOCKS5 proxy — have no
/// place in the standard forms and stay out.
public enum LinkBuilder {
    public static func link(for t: Tunnel) -> String {
        let host = authority(t.server)
        switch t.proto {
        case .hysteria2(let h):
            var q = Query()
            q["sni"] = h.tls.serverName
            q["alpn"] = alpn(h.tls.alpn)
            if h.tls.insecure { q["insecure"] = "1" }
            if let o = h.obfsPassword {
                q["obfs"] = "salamander"
                q["obfs-password"] = o
            }
            if !h.serverPorts.isEmpty {
                q["mport"] = h.serverPorts.map(hoppingRange).joined(separator: ",")
            }
            q["upmbps"] = h.upMbps.map(String.init)
            q["downmbps"] = h.downMbps.map(String.init)
            return "hysteria2://\(encode(h.password))@\(host)/\(q)#\(encode(t.name))"

        case .vless(let v):
            var q = Query()
            q["encryption"] = "none"
            q["flow"] = v.flow
            tls(v.tls, into: &q)
            transport(v.transport, into: &q)
            return "vless://\(v.uuid.uuidString.lowercased())@\(host)\(q)#\(encode(t.name))"

        case .trojan(let tr):
            var q = Query()
            tls(tr.tls, into: &q)
            transport(tr.transport, into: &q)
            return "trojan://\(encode(tr.password))@\(host)\(q)#\(encode(t.name))"

        case .shadowsocks(let s):
            // SIP002: 2022 keys are base64 already and go as they are;
            // older methods take base64url of "method:password".
            let info = s.method.hasPrefix("2022-")
                ? "\(encode(s.method)):\(encode(s.password))"
                : base64URL("\(s.method):\(s.password)")
            var q = Query()
            if let p = s.plugin {
                q["plugin"] = [p, s.pluginOptions].compactMap { $0 }.joined(separator: ";")
            }
            return "ss://\(info)@\(host)\(q)#\(encode(t.name))"

        case .vmess(let v):
            // The v2rayN format: base64 of JSON, every value a string.
            var o: [String: String] = [
                "v": "2", "ps": t.name, "add": t.server.host, "port": String(t.server.port),
                "id": v.uuid.uuidString.lowercased(), "aid": String(v.alterID), "scy": v.security,
                "type": "none", "host": "", "path": "", "tls": "",
            ]
            switch v.transport {
            case .tcp: o["net"] = "tcp"
            case .ws(let path, let h): o["net"] = "ws"; o["path"] = path; o["host"] = h ?? ""
            case .grpc(let name): o["net"] = "grpc"; o["path"] = name
            case .httpUpgrade(let path, let h): o["net"] = "httpupgrade"; o["path"] = path; o["host"] = h ?? ""
            case .http(let path, let hosts): o["net"] = "h2"; o["path"] = path; o["host"] = hosts.joined(separator: ",")
            }
            if let tls = v.tls {
                o["tls"] = "tls"
                if let sni = tls.serverName { o["sni"] = sni }
                if !tls.alpn.isEmpty { o["alpn"] = tls.alpn.joined(separator: ",") }
                if let fp = tls.fingerprint { o["fp"] = fp }
            }
            let json = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
            return "vmess://" + json.base64EncodedString()

        case .proxy(let p):
            let scheme = switch p.kind {
            case .socks5: "socks5"
            case .http: p.tls != nil ? "https" : "http"
            }
            var info = ""
            if let u = p.username {
                info = encode(u) + (p.password.map { ":" + encode($0) } ?? "") + "@"
            }
            var q = Query()
            if let tls = p.tls {
                // Only when it differs from what a reader assumes: the host.
                if tls.serverName != LinkParser.defaultSNI(t.server.host) { q["sni"] = tls.serverName }
                if tls.insecure { q["insecure"] = "1" }
            }
            return "\(scheme)://\(info)\(host)\(q)#\(encode(t.name))"
        }
    }

    // MARK: - Pieces

    /// `host:port`, an IPv6 address in brackets.
    static func authority(_ e: Endpoint) -> String {
        (e.host.contains(":") ? "[\(e.host)]" : e.host) + ":\(e.port)"
    }

    /// Shared by VLESS and Trojan (V2Ray style).
    static func tls(_ tls: TLS?, into q: inout Query) {
        guard let tls else {
            q["security"] = "none"
            return
        }
        q["security"] = tls.reality != nil ? "reality" : "tls"
        q["sni"] = tls.serverName
        q["alpn"] = alpn(tls.alpn)
        q["fp"] = tls.fingerprint
        if let r = tls.reality {
            q["pbk"] = r.publicKey
            if !r.shortID.isEmpty { q["sid"] = r.shortID }
            q["spx"] = r.spiderX
            q["pqv"] = r.mldsa65Verify
        }
        if tls.insecure { q["allowInsecure"] = "1" }
    }

    static func transport(_ t: Transport, into q: inout Query) {
        switch t {
        case .tcp:
            q["type"] = "tcp"
        case .ws(let path, let host):
            q["type"] = "ws"; q["path"] = path; q["host"] = host
        case .grpc(let name):
            q["type"] = "grpc"; q["serviceName"] = name.isEmpty ? nil : name
        case .httpUpgrade(let path, let host):
            q["type"] = "httpupgrade"; q["path"] = path; q["host"] = host
        case .http(let path, let hosts):
            q["type"] = "http"; q["path"] = path; q["host"] = hosts.isEmpty ? nil : hosts.joined(separator: ",")
        }
    }

    static func alpn(_ a: [String]) -> String? { a.isEmpty ? nil : a.joined(separator: ",") }

    /// sing-box's "20000:30000" as links write it, "20000-30000".
    static func hoppingRange(_ r: String) -> String {
        let b = r.split(separator: ":").map(String.init)
        return b.count == 2 && b[0] == b[1] ? b[0] : b.joined(separator: "-")
    }

    /// Everything but the unreserved characters percent-encoded: safe in
    /// any part of a link, and decoded the same way by every reader.
    static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func base64URL(_ s: String) -> String {
        Data(s.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Query parameters in the order set; nil values are left out.
    struct Query: CustomStringConvertible {
        private var pairs: [(String, String)] = []

        subscript(key: String) -> String? {
            get { pairs.first { $0.0 == key }?.1 }
            set {
                pairs.removeAll { $0.0 == key }
                if let newValue { pairs.append((key, newValue)) }
            }
        }

        var description: String {
            pairs.isEmpty ? "" : "?" + pairs.map { "\($0.0)=\(LinkBuilder.encode($0.1))" }.joined(separator: "&")
        }
    }
}
