#if SR_DEMO
import Foundation
import VPNCore
import VPNIPC

/// The UI demo build's helper: everything in memory, in this app. No XPC,
/// no pf, no sing-box, nothing installed — it runs next to the real app
/// without touching it or the network. Built only with `SR_DEMO`
/// (scripts/build-app.sh --demo); release builds don't contain it.
public struct DemoBackend: HelperBackend {
    public let helper: DemoHelper
    public init(helper: DemoHelper) { self.helper = helper }

    public var isInstalled: Bool { true }
    public var installs: Bool { false }
    public func send(_ request: IPC.Request) async throws -> IPC.Response {
        let r = await helper.handle(request)
        if let e = r.error { throw DemoError(text: e) }
        return r
    }
    public func speeds() -> AsyncStream<Speed>? { helper.speeds() }
}

struct DemoError: LocalizedError { let text: String; var errorDescription: String? { text } }

/// What the demo's servers do, chosen from its Demo menu.
public enum DemoScenario: String, CaseIterable, Sendable {
    case normal = "Servers Answer"
    case slowStart = "Slow Start (6 s)"
    case firstDown = "First Server Down"
    case noneAnswer = "No Server Answers"
}

public actor DemoHelper {
    public private(set) var scenario = DemoScenario.normal
    private var phase = VPNPhase.off
    private var checking = false
    private var since: Date?
    private var library: ProfileLibrary
    private var revision = 1
    private var epoch = 0

    public init() { library = Self.sample() }

    public func set(_ s: DemoScenario) {
        scenario = s
        if phase == .connected || phase == .reconnecting { applyScenario() }
    }

    func handle(_ request: IPC.Request) async -> IPC.Response {
        switch request {
        case .start:
            guard phase == .off else { return response(error: "Already on") }
            epoch += 1
            let my = epoch
            phase = .connecting
            try? await Task.sleep(for: .seconds(scenario == .slowStart ? 6 : 1.5))
            guard epoch == my else { return response() }   // turned off meanwhile
            phase = .connected
            since = Date()
            checking = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                await self?.checked(my)
            }
        case .stop, .panic:
            epoch += 1
            guard phase != .off else { break }
            phase = .stopping
            try? await Task.sleep(for: .seconds(0.5))
            phase = .off
            since = nil
            checking = false
        case .getLibrary:
            var r = response()
            r.library = library
            return r
        case .saveProfile(let p):
            if let i = library.profiles.firstIndex(where: { $0.id == p.id }) { library.profiles[i] = p } else { library.profiles.append(p) }
            if library.activeID == nil { library.activeID = p.id }
            revision += 1
        case .deleteProfile(let id):
            if id == library.activeID, phase != .off {
                return response(error: "This profile is in use. Disconnect or switch to another profile first.")
            }
            library.profiles.removeAll { $0.id == id }
            if library.activeID == id { library.activeID = library.profiles.first?.id }
            revision += 1
        case .activateProfile(let id):
            library.activeID = id
            revision += 1
            if phase == .connected {
                checking = true
                let my = epoch
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    await self?.checked(my)
                }
            }
        case .saveServers(let servers):
            library.servers = servers
            revision += 1
        case .probe:
            try? await Task.sleep(for: .seconds(1))
            return response(error: "Server checks are not part of the UI demo")
        case .status, .apiCredentials, .captiveLogin, .setDetailedLogs, .setKeptSessions, .ruleLists, .updateRuleLists:
            break
        }
        return response()
    }

    private func checked(_ my: Int) {
        guard epoch == my, phase == .connected else { return }
        checking = false
        applyScenario()
    }

    private func applyScenario() {
        if scenario == .noneAnswer {
            phase = .reconnecting
            checking = false
        } else if phase == .reconnecting {
            phase = .connected
        }
    }

    private var active: Profile? { library.profiles.first { $0.id == library.activeID } }

    private func status() -> VPNStatus {
        var s = VPNStatus(phase: phase, connectedSince: since, sessionSince: since,
                          killSwitchOn: phase != .off, checkingServers: checking)
        if phase == .reconnecting {
            s.lastError = "no server answers"
            s.reconnectAttempts = 2
        }
        guard phase == .connected, !checking, let p = active else { return s }
        let down = scenario == .firstDown
        s.routes = p.serverRoutes.map { r in
            let chain = p.chain(of: r)
            let via: RouteState.Via = down ? (chain.count > 1 ? .server(chain[1]) : .blocked) : (chain.first.map { .server($0) } ?? .blocked)
            return RouteState(id: r.id, via: via, first: chain.first)
        }
        s.servers = p.tunnels.enumerated().map { i, t in
            ServerState(id: t.id, latencyMs: down && t.id == p.serverRoutes.first.flatMap({ p.chain(of: $0).first }) ? nil : 40 + 30 * i)
        }
        return s
    }

    private func response(error: String? = nil) -> IPC.Response {
        var r = IPC.Response()
        r.error = error
        r.status = status()
        r.activeProfile = active.map { IPC.ProfileRef(id: $0.id, name: $0.name) }
        r.libraryRevision = revision
        r.helperVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        r.detailedLogs = false
        r.keptSessions = 10
        return r
    }

    /// A second's speed while connected, made up.
    nonisolated func speeds() -> AsyncStream<Speed> {
        AsyncStream { cont in
            let t = Task {
                var i = 0.0
                while !Task.isCancelled {
                    let down = Int64(900_000 + 700_000 * sin(i / 9) + Double.random(in: 0...300_000))
                    let up = Int64(90_000 + 40_000 * cos(i / 7))
                    cont.yield(Speed(down: max(down, 0), up: max(up, 0)))
                    i += 1
                    try? await Task.sleep(for: .seconds(1))
                }
                cont.finish()
            }
            cont.onTermination = { _ in t.cancel() }
        }
    }

    /// Fictitious profiles and servers.
    static func sample() -> ProfileLibrary {
        func h2(_ name: String, _ host: String) -> Tunnel {
            Tunnel(name: name, server: Endpoint(host: host, port: 443),
                   proto: .hysteria2(Hysteria2(password: "demo", tls: TLS(serverName: host))))
        }
        let nl = h2("Netherlands", "nl.example.org"), de = h2("Germany", "de.example.org")
        let proxy = Tunnel(name: "Backup Proxy", server: Endpoint(host: "198.51.100.7", port: 8000),
                           proto: .proxy(Proxy(kind: .socks5, username: "u", password: "p")))
        var home = Profile(name: "Home", tunnels: [nl, de, proxy])
        home.routes = [
            Route(name: "Claude and OpenAI", conditions: Conditions(destinations: [.domainSuffix("claude.ai"), .domainSuffix("openai.com")]),
                  target: .servers([de.id, nl.id])),
            Route(name: "Ads", conditions: Conditions(destinations: [.domainKeyword("adservice")]), target: .block),
        ]
        home.defaultRoute = Route.everythingElse(servers: [nl.id, proxy.id])
        let work = Profile.example(name: "Work", tunnels: [h2("Office", "office.example.org")])
        return ProfileLibrary(profiles: [home, work], activeID: home.id, servers: [nl, de])
    }
}
#endif
