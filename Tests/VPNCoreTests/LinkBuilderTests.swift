import Foundation
import Testing
@testable import VPNCore

// All servers, passwords and keys below are fictitious.

/// A server made into a link and read back is the same server, with
/// nothing to warn about — whichever way it was added.
@Suite struct LinkBuilderTests {
    static let uuid = UUID(uuidString: "8F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9")!
    static let odd = "p@ss:w/rd?#&=+ %ü"

    static let servers: [Tunnel] = [
        Tunnel(name: "Hysteria · Zürich", server: Endpoint(host: "h.example.org", port: 8443),
               proto: .hysteria2(Hysteria2(password: odd, obfsPassword: "salt+/=", tls: TLS(serverName: "cdn.example.org",
                   alpn: ["h3"], insecure: true), serverPorts: ["20000:30000", "443:443"], upMbps: 50, downMbps: 200))),
        Tunnel(name: "hy2 on IP", server: Endpoint(host: "203.0.113.7", port: 443),
               proto: .hysteria2(Hysteria2(password: "pw", tls: TLS()))),
        Tunnel(name: "Reality", server: Endpoint(host: "203.0.113.10", port: 443),
               proto: .vless(VLESS(uuid: uuid, flow: "xtls-rprx-vision",
                   tls: TLS(serverName: "www.example.com", fingerprint: "chrome",
                            reality: .init(publicKey: "Zm9vYmFyYmF6cXV4Zm9vYmFyYmF6cXV4Zm9vYmFyYmE", shortID: "ab12")))))
        ,
        Tunnel(name: "vless ws", server: Endpoint(host: "2001:db8::1", port: 8443),
               proto: .vless(VLESS(uuid: uuid, tls: TLS(serverName: "front.example.org", alpn: ["h2", "http/1.1"], insecure: true),
                                   transport: .ws(path: "/ws?ed=2048", host: "front.example.org")))),
        Tunnel(name: "vless plain grpc", server: Endpoint(host: "g.example.org", port: 80),
               proto: .vless(VLESS(uuid: uuid, transport: .grpc(serviceName: "svc")))),
        Tunnel(name: "trojan", server: Endpoint(host: "t.example.org", port: 443),
               proto: .trojan(Trojan(password: odd, tls: TLS(serverName: "t.example.org", fingerprint: "firefox"),
                                     transport: .httpUpgrade(path: "/up", host: "t.example.org")))),
        Tunnel(name: "trojan no tls", server: Endpoint(host: "t.example.org", port: 8080),
               proto: .trojan(Trojan(password: "pw", tls: nil, transport: .http(path: "/h2", host: ["a.example.org", "b.example.org"])))),
        Tunnel(name: "ss classic", server: Endpoint(host: "s.example.org", port: 8388),
               proto: .shadowsocks(Shadowsocks(method: "chacha20-ietf-poly1305", password: odd))),
        Tunnel(name: "ss 2022 obfs", server: Endpoint(host: "s.example.org", port: 8389),
               proto: .shadowsocks(Shadowsocks(method: "2022-blake3-aes-128-gcm", password: "AAECAwQFBgcICQoLDA0ODw==",
                                               plugin: "obfs-local", pluginOptions: "obfs=http;obfs-host=www.example.com"))),
        Tunnel(name: "vmess ws", server: Endpoint(host: "v.example.org", port: 443),
               proto: .vmess(VMess(uuid: uuid, security: "aes-128-gcm", alterID: 0,
                                   tls: TLS(serverName: "v.example.org", alpn: ["http/1.1"], fingerprint: "safari"),
                                   transport: .ws(path: "/v", host: "v.example.org")))),
        Tunnel(name: "vmess tcp", server: Endpoint(host: "198.51.100.9", port: 10086),
               proto: .vmess(VMess(uuid: uuid))),
        Tunnel(name: "socks", server: Endpoint(host: "198.51.100.4", port: 8000),
               proto: .proxy(Proxy(kind: .socks5, username: "alice", password: odd))),
        Tunnel(name: "socks open", server: Endpoint(host: "proxy.example.org", port: 1080),
               proto: .proxy(Proxy(kind: .socks5))),
        Tunnel(name: "http", server: Endpoint(host: "proxy.example.org", port: 3128),
               proto: .proxy(Proxy(kind: .http, username: "bob", password: "pw"))),
        Tunnel(name: "https", server: Endpoint(host: "proxy.example.org", port: 443),
               proto: .proxy(Proxy(kind: .http, username: "u", password: "p", tls: TLS(serverName: "proxy.example.org")))),
        Tunnel(name: "https odd sni", server: Endpoint(host: "198.51.100.5", port: 8443),
               proto: .proxy(Proxy(kind: .http, tls: TLS(serverName: "proxy.example.org", insecure: true)))),
    ]

    @Test(arguments: servers)
    func readsBackAsTheSameServer(_ t: Tunnel) throws {
        let link = LinkBuilder.link(for: t)
        let r = try LinkParser.parse(link, id: t.id)
        #expect(r.warnings.isEmpty, "\(link)")
        var back = r.tunnel
        back.origin = t.origin
        #expect(back == t, "\(link)")
    }

    @Test func standardShapes() throws {
        #expect(LinkBuilder.link(for: Self.servers[1]) == "hysteria2://pw@203.0.113.7:443/#hy2%20on%20IP")
        #expect(LinkBuilder.link(for: Self.servers[11]).hasPrefix("socks5://alice:p%40ss%3Aw%2Frd"))
        #expect(LinkBuilder.link(for: Self.servers[3]).contains("@[2001:db8::1]:8443?"))
        #expect(LinkBuilder.link(for: Self.servers[7]).hasPrefix("ss://Y2hhY2hhMjAtaWV0Zi1wb2x5MTMwNT"))
        #expect(LinkBuilder.link(for: Self.servers[13]) == "http://bob:pw@proxy.example.org:3128#http")
    }

    /// This client's own settings stay out: the link is the server's.
    @Test func clientSettingsStayOut() {
        var t = Self.servers[5]
        t.multiplex = Multiplex()
        t.tlsFragment = .records
        #expect(LinkBuilder.link(for: t) == LinkBuilder.link(for: Self.servers[5]))
    }
}
