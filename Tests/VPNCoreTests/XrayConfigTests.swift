import Foundation
import Testing
@testable import VPNCore

// Fictitious servers and secrets throughout.

struct XrayConfigTests {
    static let uuid = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static let key = "ZcUXAS9Ch2aP6IAJBcrLFmdPtjQxAm1sWaA2hvpWtXc"

    static func reality(_ transport: Transport = .tcp, flow: String? = "xtls-rprx-vision", fp: String? = "firefox",
                        spider: String? = nil, pqv: String? = nil) -> Tunnel {
        Tunnel(name: "R", server: Endpoint(host: "r.example.org", port: 443),
               proto: .vless(VLESS(uuid: uuid, flow: flow,
                                   tls: TLS(serverName: "www.example.com", fingerprint: fp,
                                            reality: .init(publicKey: key, shortID: "ab12", spiderX: spider, mldsa65Verify: pqv)),
                                   transport: transport)))
    }

    // MARK: Which servers

    @Test func carriesRealityOverTCPAndGRPC() {
        #expect(XrayConfig.carries(Self.reality()))
        #expect(XrayConfig.carries(Self.reality(.grpc(serviceName: "svc"), flow: nil)))
    }

    @Test func leavesTheRestToSingBox() {
        // Not Reality, or a transport Xray's Reality lacks, or sing-box's
        // multiplexing: sing-box, as before.
        #expect(!XrayConfig.carries(Self.reality(.ws(path: "/", host: nil), flow: nil)))
        #expect(!XrayConfig.carries(Self.reality(.http(path: "/", host: []), flow: nil)))
        var mux = Self.reality(flow: nil)
        mux.multiplex = Multiplex(kind: .h2mux)
        #expect(!XrayConfig.carries(mux))
        #expect(!XrayConfig.carries(Fixtures.h2))
        let plain = Tunnel(name: "V", server: Endpoint(host: "v.example.org", port: 443),
                           proto: .vless(VLESS(uuid: Self.uuid, tls: TLS(serverName: "v.example.org"))))
        #expect(!XrayConfig.carries(plain))
        let trojan = Tunnel(name: "T", server: Endpoint(host: "t.example.org", port: 443), proto: .trojan(Trojan(password: "p")))
        #expect(!XrayConfig.carries(trojan))
    }

    // MARK: Xray's config

    @Test func golden() throws {
        let text = try #require(try XrayConfig.generate([Fixtures.vless], link: Fixtures.xray)).text + "\n"
        let file = SingBoxConfigTests.goldenDir.appendingPathComponent("xray.json")
        if ProcessInfo.processInfo.environment["UPDATE_GOLDEN"] != nil {
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        #expect(text == (try String(contentsOf: file, encoding: .utf8)), "generated config differs from golden/xray.json")
    }

    @Test func noneWithoutServers() throws {
        #expect(try XrayConfig.generate([], link: Fixtures.xray) == nil)
    }

    @Test func eachServerHasItsPortWithThePassword() throws {
        let a = Self.reality(), b = Self.reality(.grpc(serviceName: "svc"), flow: nil)
        let link = XrayConfig.Link(dial: .init(port: 30000, username: "d", password: "DP"),
                                   ports: [a.id: 30001, b.id: 30002], username: "u", password: "UP")
        let x = try #require(try XrayConfig.generate([a, b], link: link))
        guard case .array(let inbounds)? = x["inbounds"] else { Issue.record("no inbounds"); return }
        #expect(inbounds.count == 2)
        for (i, t) in [a, b].enumerated() {
            let inbound = inbounds[i]
            #expect(inbound["listen"] == "127.0.0.1")
            #expect(inbound["port"] == .int(Int(link.ports[t.id]!)))
            #expect(inbound["settings"]?["auth"] == "password")
            #expect(inbound["settings"]?["accounts"] == [["user": "u", "pass": "UP"]])
        }
        // Each inbound goes to its own server, nothing else anywhere.
        guard case .array(let rules)? = x["routing"]?["rules"] else { Issue.record("no rules"); return }
        #expect(rules == [
            ["type": "field", "inboundTag": [.string("in-" + SingBoxConfig.tag(a.id))], "outboundTag": .string(SingBoxConfig.tag(a.id))],
            ["type": "field", "inboundTag": [.string("in-" + SingBoxConfig.tag(b.id))], "outboundTag": .string(SingBoxConfig.tag(b.id))],
        ])
        guard case .array(let outbounds)? = x["outbounds"] else { Issue.record("no outbounds"); return }
        #expect(outbounds.first?["protocol"] == "blackhole", "what matches no rule goes nowhere")
    }

    @Test func serversAreReachedThroughSingBox() throws {
        let t = Self.reality()
        let link = XrayConfig.Link(dial: .init(port: 30000, username: "d", password: "DP"), ports: [t.id: 30001],
                                   username: "u", password: "UP")
        let x = try #require(try XrayConfig.generate([t], link: link))
        guard case .array(let outbounds)? = x["outbounds"] else { Issue.record("no outbounds"); return }
        let server = try #require(outbounds.first { $0["tag"] == .string(SingBoxConfig.tag(t.id)) })
        #expect(server["streamSettings"]?["sockopt"]?["dialerProxy"] == "sing-box")
        let dial = try #require(outbounds.first { $0["tag"] == "sing-box" })
        #expect(dial["protocol"] == "socks")
        #expect(dial["settings"]?["servers"] == [["address": "127.0.0.1", "port": 30000, "users": [["user": "d", "pass": "DP"]]]])
        // Names go to sing-box as names: Xray resolves nothing itself.
        #expect(x["routing"]?["domainStrategy"] == "AsIs")
        #expect(x["dns"] == nil)
    }

    @Test func realitySettings() throws {
        let t = Self.reality(spider: "/0a1b2c3d4e5f607", pqv: "PQVKEY")
        let o = XrayConfig.outbound(t, tag: "x")
        let r = try #require(o["streamSettings"]?["realitySettings"])
        #expect(r["serverName"] == "www.example.com")
        #expect(r["fingerprint"] == "firefox")
        #expect(r["publicKey"] == .string(Self.key))
        #expect(r["shortId"] == "ab12")
        #expect(r["spiderX"] == "/0a1b2c3d4e5f607")
        #expect(r["mldsa65Verify"] == "PQVKEY")
        #expect(o["streamSettings"]?["network"] == "raw")
        #expect(o["settings"]?["vnext"] == [["address": "r.example.org", "port": 443,
                                            "users": [["id": .string(Self.uuid.uuidString.lowercased()), "encryption": "none",
                                                       "flow": "xtls-rprx-vision"]]]])
    }

    @Test func realityWithoutFingerprintImitatesChrome() {
        let r = XrayConfig.outbound(Self.reality(fp: nil), tag: "x")["streamSettings"]?["realitySettings"]
        #expect(r?["fingerprint"] == "chrome")
        #expect(r?["spiderX"] == nil)
        #expect(r?["mldsa65Verify"] == nil)
    }

    @Test func grpc() {
        let o = XrayConfig.outbound(Self.reality(.grpc(serviceName: "svc"), flow: nil), tag: "x")
        #expect(o["streamSettings"]?["network"] == "grpc")
        #expect(o["streamSettings"]?["grpcSettings"] == ["serviceName": "svc"])
        #expect(o["settings"]?["vnext"]?.arrayFirst?["users"]?.arrayFirst?["flow"] == "")
    }

    @Test func logLevels() {
        #expect(XrayConfig.level("warn") == "warning")
        #expect(XrayConfig.level("info") == "info")
        #expect(XrayConfig.level("debug") == "debug")
        #expect(XrayConfig.level("trace") == "debug")
        #expect(XrayConfig.level("error") == "error")
    }

    @Test func refusesAMissingPort() {
        let link = XrayConfig.Link(dial: .init(port: 1, username: "d", password: "p"), ports: [:], username: "u", password: "p")
        #expect(throws: SingBoxConfig.Failure.badEnvironment("no local port for Xray")) {
            try XrayConfig.generate([Self.reality()], link: link)
        }
    }

    // MARK: sing-box's side

    @Test func singBoxNeedsXraysPorts() {
        var env = Fixtures.env
        env.xray = nil
        #expect(throws: SingBoxConfig.Failure.badEnvironment("no local port for Xray")) {
            try SingBoxConfig.generate(Fixtures.profile, env: env)
        }
    }

    @Test func noXrayWithoutRealityServers() throws {
        var env = Fixtures.env
        env.xray = nil
        let p = Profile.example(tunnels: [Fixtures.h2])
        let text = try SingBoxConfig.generate(p, env: env).text
        #expect(!text.contains("xray-dial"))
    }

    @Test func xraysConnectionsGoDirectBeforeAnyRule() throws {
        let c = try SingBoxConfig.generate(Fixtures.profile, env: Fixtures.env)
        guard case .array(let rules)? = c["route"]?["rules"] else { Issue.record("no rules"); return }
        #expect(rules.first == ["inbound": ["xray-dial"], "action": "route", "outbound": "direct"])
        guard case .array(let inbounds)? = c["inbounds"] else { Issue.record("no inbounds"); return }
        let dial = try #require(inbounds.first { $0["tag"] == "xray-dial" })
        #expect(dial["listen"] == "127.0.0.1")
        #expect(dial["listen_port"] == 19100)
        #expect(dial["users"] == [["username": "xray", "password": "XRAY-DIAL"]])
    }

    @Test func theServerIsXraysPort() throws {
        let c = try SingBoxConfig.generate(Fixtures.profile, env: Fixtures.env)
        guard case .array(let outbounds)? = c["outbounds"] else { Issue.record("no outbounds"); return }
        let o = try #require(outbounds.first { $0["tag"] == .string(SingBoxConfig.tag(Fixtures.vlessID)) })
        #expect(o == ["type": "socks", "tag": .string(SingBoxConfig.tag(Fixtures.vlessID)), "version": "5",
                      "server": "127.0.0.1", "server_port": 19101, "username": "silentroute", "password": "XRAY-IN"])
        // The selectors and the route's members are unchanged: the clash
        // API checks and switches it as any other server.
        #expect(outbounds.contains { $0["type"] == "selector" && $0["outbounds"]?.contains(.string(SingBoxConfig.tag(Fixtures.vlessID))) == true })
    }

    @Test func probeOfAnXrayServer() throws {
        let c = try SingBoxConfig.probe(Fixtures.vless, socksPort: 1080, auth: ("u", "p"), direct: true, xray: Fixtures.xray)
        #expect(c["route"]?["rules"] == [["inbound": ["xray-dial"], "action": "route", "outbound": "direct"]])
        #expect(c.text.contains("\"server_port\" : 19101"))
        #expect(throws: SingBoxConfig.Failure.badEnvironment("no local port for Xray")) {
            try SingBoxConfig.probe(Fixtures.vless, socksPort: 1080)
        }
        // Not an Xray server: no Xray side, even if one is given.
        let h2 = try SingBoxConfig.probe(Fixtures.h2, socksPort: 1080, xray: Fixtures.xray)
        #expect(!h2.text.contains("xray-dial"))
    }

    @Test func placeholderCoversEveryServer() throws {
        let a = Self.reality(), b = Self.reality(.grpc(serviceName: "s"), flow: nil)
        let link = XrayConfig.Link.placeholder(for: [a, b])
        #expect(Set(link.ports.keys) == [a.id, b.id])
        #expect(Set(link.ports.values).count == 2)
        #expect(!link.ports.values.contains(link.dial.port))
    }

    // MARK: Validation

    @Test func postQuantumKeyNeedsXray() {
        var t = Self.reality(.ws(path: "/", host: nil), flow: nil, pqv: "K")
        let issues = Validation.check(Profile(name: "p", tunnels: [t])).filter { $0.severity == .error }
        #expect(issues.contains { $0.message.contains("post-quantum") })
        t = Self.reality(pqv: "K")
        #expect(!Validation.check(Profile(name: "p", tunnels: [t])).contains { $0.message.contains("post-quantum") })
    }
}

/// The same, fed to the real Xray (`xray run -test`): it accepts what is
/// generated. Skipped without the binary (scripts/fetch-xray.sh).
@Suite(.enabled(if: Xray.path != nil, "Xray binary not found"))
struct XrayCheckTests {
    @Test func generatedConfigIsAccepted() throws {
        let tunnels = [XrayConfigTests.reality(spider: "/", pqv: nil),
                       XrayConfigTests.reality(.grpc(serviceName: "svc"), flow: nil, fp: "chrome")]
        var ports: [UUID: UInt16] = [:]
        for (i, t) in tunnels.enumerated() { ports[t.id] = UInt16(31001 + i) }
        let link = XrayConfig.Link(dial: .init(port: 31000, username: "d", password: "p"), ports: ports, username: "u", password: "p")
        try Xray.test(try #require(try XrayConfig.generate(tunnels, link: link)))
        try Xray.test(try #require(try XrayConfig.generate([Fixtures.vless], link: Fixtures.xray)))
    }

    @Test func pinnedBuildIsTheOneTested() throws {
        let out = try Xray.run(["version"])
        #expect(out.contains("Xray \(VPNCore.xrayVersion) "), "\(out)")
    }

    /// The chain without a server: sing-box (a SOCKS port for the test, as
    /// the TUN) → Xray → back into sing-box's port for Xray → out to a
    /// local listener standing in for the server. The listener must see
    /// Xray's TLS hello, with the Reality server name, arriving through
    /// sing-box (its log names the inbound).
    @Test(.enabled(if: SingBox.path != nil, "sing-box binary not found"))
    func chainReachesTheServerThroughSingBox() async throws {
        let server = try Listener()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("silentroute-chain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var t = XrayConfigTests.reality()
        t.server = Endpoint(host: "127.0.0.1", port: server.port)
        let client = SingBox.freePort()
        let link = XrayConfig.Link(dial: .init(port: SingBox.freePort(), username: "d", password: "DP"),
                                   ports: [t.id: SingBox.freePort()], username: "u", password: "UP")
        var sb = try SingBoxConfig.probe(t, socksPort: client, xray: link)
        sb = sb.setting("log", ["level": "info"])
        let sbFile = dir.appendingPathComponent("sb.json"), xrFile = dir.appendingPathComponent("xr.json")
        try sb.encoded().write(to: sbFile)
        try #require(try XrayConfig.generate([t], link: link)).encoded().write(to: xrFile)

        let sbLog = dir.appendingPathComponent("sb.log"), xrLog = dir.appendingPathComponent("xr.log")
        let xray = try Xray.start(["run", "-c", xrFile.path], log: xrLog, path: Xray.path!)
        defer { xray.terminate(); xray.waitUntilExit() }
        let singBox = try Xray.start(["run", "-c", sbFile.path, "--disable-color"], log: sbLog, path: SingBox.path!)
        defer { singBox.terminate(); singBox.waitUntilExit() }
        for _ in 0..<100 where !(Listener.isOpen(client) && Listener.isOpen(link.ports[t.id]!)) {
            try await Task.sleep(for: .milliseconds(50))
        }

        // A request into sing-box's port, as an app's would come in.
        let req = Process()
        req.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        req.arguments = ["-s", "-m", "5", "-x", "socks5h://127.0.0.1:\(client)", "http://site.example/"]
        req.standardOutput = FileHandle.nullDevice
        req.standardError = FileHandle.nullDevice
        try req.run()
        let hello = server.firstBytes(timeout: 8)
        req.waitUntilExit()
        #expect(hello.count > 5 && hello[0] == 0x16, "a TLS handshake reaches the server")
        #expect(String(decoding: hello, as: UTF8.self).contains("www.example.com"), "with the Reality server name")
        let log = (try? String(contentsOf: sbLog, encoding: .utf8)) ?? ""
        #expect(log.contains("inbound/socks[xray-dial]"), "through sing-box's port for Xray:\n\(log)")
    }
}

enum Xray {
    static let path: String? = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var u = utsname()
        uname(&u)
        let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        let arch = machine == "arm64" ? "arm64" : "amd64"
        let candidates: [String?] = [ProcessInfo.processInfo.environment["XRAY"],
                                     root.appendingPathComponent("Resources/xray/xray-darwin-\(arch)").path]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    @discardableResult
    static func run(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path!)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw SingBox.CheckFailed(description: out) }
        return out
    }

    static func test(_ config: JSON) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("xray-\(UUID().uuidString).json")
        try config.encoded().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try run(["run", "-test", "-c", file.path])
    }

    static func start(_ args: [String], log: URL, path: String) throws -> Process {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = try FileHandle(forWritingTo: log)
        p.standardError = p.standardOutput
        try p.run()
        return p
    }
}

/// A TCP listener on 127.0.0.1 standing in for a server: what the first
/// connection sends first.
final class Listener: @unchecked Sendable {
    let fd: Int32
    let port: UInt16

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        port = UInt16(bigEndian: addr.sin_port)
        guard ok, listen(fd, 4) == 0 else { throw SingBox.CheckFailed(description: "cannot listen") }
    }

    deinit { close(fd) }

    func firstBytes(timeout: Double) -> [UInt8] {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, Int32(timeout * 1000)) == 1 else { return [] }
        let c = accept(fd, nil, nil)
        guard c >= 0 else { return [] }
        defer { close(c) }
        var q = pollfd(fd: c, events: Int16(POLLIN), revents: 0)
        guard poll(&q, 1, Int32(timeout * 1000)) == 1 else { return [] }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(c, &buf, buf.count)
        return n > 0 ? Array(buf.prefix(n)) : []
    }

    static func isOpen(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }
}

extension JSON {
    var arrayFirst: JSON? {
        if case .array(let a) = self { return a.first }
        return nil
    }

    func contains(_ v: JSON) -> Bool {
        if case .array(let a) = self { return a.contains(v) }
        return false
    }

    func setting(_ key: String, _ value: JSON) -> JSON {
        guard case .object(var o) = self else { return self }
        o[key] = value
        return .object(o)
    }
}
