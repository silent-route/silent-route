import Foundation
import Testing
@testable import VPNCore
@testable import VPNHelperKit

/// The controller's side of Xray (`XrayConfig`): a profile with a Reality
/// server starts both engines, linked by the ports and passwords of that
/// start.
struct XrayControllerTests {
    static let reality = Tunnel(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000c3")!, name: "R",
                                server: Endpoint(host: "r.example.org", port: 443),
                                proto: .vless(VLESS(uuid: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
                                                    flow: "xtls-rprx-vision",
                                                    tls: TLS(serverName: "www.example.com", fingerprint: "firefox",
                                                             reality: .init(publicKey: "ZcUXAS9Ch2aP6IAJBcrLFmdPtjQxAm1sWaA2hvpWtXc",
                                                                            shortID: "ab12", spiderX: "/")))))

    static func object(_ d: Data?) -> [String: Any]? {
        d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    @Test func realityServerStartsXrayLinkedToSingBox() async throws {
        let h = Harness(captivePort: 41000, tunnels: [Self.reality, Harness.h2])
        try await h.startChecked()
        #expect(await h.controller.status.phase == .connected)
        let sb = try #require(Self.object(await h.world.lastConfig))
        let xr = try #require(Self.object(await h.world.lastXrayConfig))

        // sing-box: the server is Xray's port; Xray's own connections come
        // back on sing-box's port for it.
        let outbounds = try #require(sb["outbounds"] as? [[String: Any]])
        let server = try #require(outbounds.first { $0["tag"] as? String == SingBoxConfig.tag(Self.reality.id) })
        #expect(server["type"] as? String == "socks")
        let inbounds = try #require(sb["inbounds"] as? [[String: Any]])
        let dial = try #require(inbounds.first { $0["tag"] as? String == "xray-dial" })
        let dialUser = try #require((dial["users"] as? [[String: String]])?.first)

        // Xray: listens where sing-box sends the server's traffic, with the
        // same password, and dials sing-box's port with its password.
        let xin = try #require((xr["inbounds"] as? [[String: Any]])?.first)
        #expect(xin["port"] as? Int == server["server_port"] as? Int)
        let account = try #require(((xin["settings"] as? [String: Any])?["accounts"] as? [[String: String]])?.first)
        #expect(account["user"] == server["username"] as? String)
        #expect(account["pass"] == server["password"] as? String)
        let xout = try #require((xr["outbounds"] as? [[String: Any]])?.first { $0["tag"] as? String == "sing-box" })
        let target = try #require(((xout["settings"] as? [String: Any])?["servers"] as? [[String: Any]])?.first)
        #expect(target["port"] as? Int == dial["listen_port"] as? Int)
        let dialAuth = try #require((target["users"] as? [[String: String]])?.first)
        #expect(dialAuth["user"] == dialUser["username"])
        #expect(dialAuth["pass"] == dialUser["password"])

        // Every port its own, all from the free ones asked for.
        let api = (sb["experimental"] as? [String: Any]).flatMap { ($0["clash_api"] as? [String: Any])?["external_controller"] as? String }
        let ports = [xin["port"] as? Int, dial["listen_port"] as? Int,
                     inbounds.first { $0["tag"] as? String == "captive-in" }?["listen_port"] as? Int,
                     api.flatMap { Int($0.split(separator: ":").last ?? "") }].compactMap { $0 }
        #expect(ports.count == 4 && Set(ports).count == 4)
        #expect(ports.allSatisfy { (41000..<41004).contains($0) })
        // Fresh secrets, not the placeholder's.
        #expect(account["pass"] != "-" && dialUser["password"] != "-")
        #expect(account["pass"] != dialUser["password"])
    }

    @Test func freshPasswordsEachStart() async throws {
        let h = Harness(captivePort: 41100, tunnels: [Self.reality])
        try await h.startChecked()
        let first = await h.world.lastXrayConfig
        await h.controller.stop()
        try await h.startChecked()
        let second = await h.world.lastXrayConfig
        #expect(first != nil && second != nil && first != second)
    }

    @Test func noXrayWithoutRealityServers() async throws {
        let h = Harness(captivePort: 41200)
        try await h.startChecked()
        #expect(await h.world.lastXrayConfig == nil)
        let sb = try #require(Self.object(await h.world.lastConfig))
        #expect(!(String(decoding: try JSONSerialization.data(withJSONObject: sb), as: UTF8.self)).contains("xray-dial"))
    }

    @Test func switchingToARealityProfileWhileConnected() async throws {
        let h = Harness(captivePort: 41300)
        try await h.startChecked()
        var p = Profile.example(tunnels: [Self.reality])
        p.id = await h.controller.profile.id
        p.defaultRoute.target = .servers([Self.reality.id])
        try await h.controller.update(profile: p)
        #expect(await h.wait(for: .connected) { _ in true })
        #expect(await h.waitWorld { $0.lastXrayConfig != nil })
    }
}
