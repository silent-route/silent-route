import Foundation
import Testing
import VPNCore
import VPNRuntime

/// Real servers, by hand only: `SR_LIVE_LINKS=<file of links> scripts/test.sh
/// --filter LiveServerTests`. Each link is checked as the app checks a
/// server (`Probe`): sing-box, and Xray next to it for the servers it
/// carries, then a request through them. Never in CI; the links stay in
/// that file, out of the repository.
@Suite(.enabled(if: LiveLinks.all != nil, "SR_LIVE_LINKS not set"))
struct LiveServerTests {

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static var arch: String {
        var u = utsname()
        uname(&u)
        let m = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        return m == "arm64" ? "arm64" : "amd64"
    }

    @Test func everyServerAnswers() async throws {
        let singBox = Self.root.appendingPathComponent("Resources/sing-box/sing-box-darwin-\(Self.arch)").path
        let xray = Self.root.appendingPathComponent("Resources/xray/xray-darwin-\(Self.arch)").path
        for link in LiveLinks.all ?? [] {
            let t = try LinkParser.parse(link).tunnel
            do {
                let r = try await Probe.run(t, singBox: singBox, xray: xray)
                print("live: \(t.proto.displayName) via \(XrayConfig.carries(t) ? "Xray" : "sing-box"): \(r.country ?? "?") \(r.latencyMs) ms")
            } catch {
                Issue.record("\(t.proto.displayName) via \(XrayConfig.carries(t) ? "Xray" : "sing-box"): \(error)")
            }
        }
    }
}

extension LiveServerTests {
    /// With SR_LIVE_DUMP=<folder>: the configs a check of each Xray server
    /// runs (sing-box's, Xray's), to run elsewhere by hand.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SR_LIVE_DUMP"] != nil))
    func dumpConfigs() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SR_LIVE_DUMP"]!)
        for (i, link) in (LiveLinks.all ?? []).enumerated() {
            let t = try LinkParser.parse(link).tunnel
            guard XrayConfig.carries(t) else { continue }
            let base = UInt16(32000 + i * 10)
            let l = XrayConfig.Link(dial: .init(port: base + 1, username: "xray", password: Secret.random()),
                                    ports: [t.id: base + 2], username: "probe", password: Secret.random())
            try SingBoxConfig.probe(t, socksPort: base, direct: true, xray: l).encoded()
                .write(to: dir.appendingPathComponent("sb\(i).json"), options: .atomic)
            try XrayConfig.generate([t], link: l)!.encoded().write(to: dir.appendingPathComponent("xr\(i).json"), options: .atomic)
        }
    }
}

enum LiveLinks {
    static let all: [String]? = ProcessInfo.processInfo.environment["SR_LIVE_LINKS"].flatMap {
        (try? String(contentsOfFile: $0, encoding: .utf8))?.split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
