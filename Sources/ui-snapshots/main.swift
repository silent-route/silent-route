import AppKit
@testable import SilentRouteUI
import SwiftUI
import VPNCore
import VPNIPC

// Renders the UI offscreen into PNGs for layout review — no screen-recording
// permission needed. Debug builds only (uses @testable import).
//
//   swift run ui-snapshots [output-dir]      default: build/snapshots

struct FakeBackend: HelperBackend {
    var isInstalled: Bool { true }
    func send(_ request: IPC.Request) async throws -> IPC.Response { IPC.Response() }
}

/// Controls drawn as in the app in front (a switch that is on is in the
/// accent colour), without taking the focus from anyone.
final class SnapshotApp: NSApplication {
    override var isActive: Bool { true }
}

final class SnapshotWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

// Before anything asks for NSApplication.shared.
let snapshotApp = SnapshotApp.shared

// MARK: Sample data (fictitious servers)

let nl = Tunnel(name: "Netherlands", server: Endpoint(host: "nl.example.org", port: 443),
                proto: .hysteria2(Hysteria2(password: "x", tls: TLS(serverName: "nl.example.org"))))
let de = Tunnel(name: "Germany Reality", server: Endpoint(host: "203.0.113.10", port: 443),
                proto: .vless(VLESS(uuid: UUID(), flow: "xtls-rprx-vision",
                                    tls: TLS(serverName: "www.example.com", fingerprint: "chrome",
                                             reality: .init(publicKey: String(repeating: "A", count: 43), shortID: "ab")))))
let lv = Tunnel(name: "Backup Proxy", server: Endpoint(host: "198.51.100.7", port: 8000),
                proto: .proxy(Proxy(kind: .socks5, username: "u", password: "p")))

let ai = Route(name: "Claude and OpenAI", conditions: Conditions(
    destinations: [.domainSuffix("claude.ai"), .domainSuffix("anthropic.com"), .domainSuffix("openai.com"), .domainSuffix("chatgpt.com")],
    apps: [.bundle(path: "/Applications/Claude.app")]), target: .servers([de.id]))
let streaming = Route(name: "Streaming", conditions: Conditions(destinations: [.domainSuffix("video.example"), .domainKeyword("stream")]),
                  target: .servers([lv.id, nl.id, de.id]), killSwitch: false)
let home: Profile = {
    var p = Profile(name: "Home", tunnels: [nl, de, lv])
    p.lists = [RuleList(name: "geoip-cn", url: "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs"),
               RuleList(name: "blocked-sites", url: "https://example.org/lists/blocked-sites.txt")]
    p.routes = [
        Route(name: "Domestic", conditions: Conditions(destinations: [.list("geoip-cn"), .domainSuffix("cn")]), target: .direct),
        ai, streaming,
        Route(name: "Torrents", enabled: false,
              conditions: Conditions(apps: [.processName("transmission")], ports: [PortRange(6881, 6889)]), target: .direct),
        Route(name: "Ads", conditions: Conditions(destinations: [.domainKeyword("adservice")]), target: .block),
    ]
    p.defaultRoute = Route.everythingElse(servers: [nl.id, lv.id])
    return p
}()
let work = Profile.example(name: "Work", tunnels: [nl])
let empty = Profile(name: "Draft")
let library = ProfileLibrary(profiles: [home, work, empty], activeID: home.id, servers: [nl, de])

/// Netherlands is down: "Everything else" runs through the backup proxy; Streaming is on
/// its first server, the proxy; Claude/OpenAI on Germany.
let connected = VPNStatus(phase: .connected, connectedSince: Date().addingTimeInterval(-4330), killSwitchOn: true,
                          servers: [ServerState(id: nl.id, latencyMs: nil), ServerState(id: de.id, latencyMs: 84),
                                    ServerState(id: lv.id, latencyMs: 132)],
                          routes: [RouteState(id: home.defaultRoute.id, via: .server(lv.id)),
                                   RouteState(id: ai.id, via: .server(de.id)),
                                   RouteState(id: streaming.id, via: .server(lv.id))])
let reconnecting = VPNStatus(phase: .reconnecting, killSwitchOn: true, lastError: "no server answers", reconnectAttempts: 3)
let speed = Speed(down: 2_516_582, up: 184_320)

@MainActor func model(_ helper: AppModel.HelperState = .ready, _ status: VPNStatus = VPNStatus(phase: .off),
                      _ lib: ProfileLibrary = library, speed: Speed? = nil, notice: AppModel.Notice? = nil) -> AppModel {
    AppModel(preview: FakeBackend(), helper: helper, status: status, library: lib, speed: speed,
             session: speed.map { _ in Speed(down: 1_932_735_283, up: 88_080_384) }, notice: notice,
             history: speed == nil ? SpeedHistory() : sampleHistory())
}

/// Forty minutes of a session, with a short reconnect in the middle.
func sampleHistory() -> SpeedHistory {
    var h = SpeedHistory()
    let now = Date()
    for i in 0..<2400 {
        let t = Double(i)
        let time = now.addingTimeInterval(t - 2400)
        if (1300..<1310).contains(i) {
            if i == 1300 { h.pause(at: time) }
            continue
        }
        h.add(Speed(down: Int64(900_000 + 700_000 * sin(t / 90) + Double((i * 7919) % 300_000)),
                    up: Int64(90_000 + 40_000 * cos(t / 70))), at: time)
    }
    return h
}

@MainActor func sampleMonitor() -> TrafficMonitor {
    let now = Date()
    func app(_ path: String) -> TrafficMonitor.AppRef { TrafficMonitor.app(path + " (user)") }
    let conns: [TrafficMonitor.Connection] = [
        .init(id: "1", app: app("/Applications/Safari.app/Contents/MacOS/Safari"), host: "www.youtube.com", port: "443", network: "TCP",
              route: "Everything else", exit: "Backup Proxy", viaFallback: true, start: now.addingTimeInterval(-340),
              download: 182_000_000, upload: 2_400_000, downRate: 1_830_000, upRate: 41_000),
        .init(id: "2", app: app("/Applications/Telegram.app/Contents/MacOS/Telegram"), host: "149.154.167.51", port: "443", network: "TCP",
              route: "Streaming", exit: "Backup Proxy", viaFallback: false, start: now.addingTimeInterval(-3900),
              download: 12_300_000, upload: 1_100_000, downRate: 12_000, upRate: 3_000),
        .init(id: "3", app: app("/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper"),
              host: "claude.ai", port: "443", network: "TCP", route: "Claude and OpenAI", exit: "Germany Reality", viaFallback: false, start: now.addingTimeInterval(-1200), download: 4_200_000, upload: 800_000, downRate: 2_100, upRate: 900),
        .init(id: "4", app: app("/usr/bin/curl"), host: "ipinfo.io", port: "443", network: "TCP", route: "Everything else", exit: "Backup Proxy", viaFallback: true, start: now.addingTimeInterval(-3), download: 4_581, upload: 550),
        .init(id: "5", app: app("/Applications/Safari.app/Contents/MacOS/Safari"), host: "news.example.cn", port: "443", network: "UDP",
              route: "Domestic", exit: "Direct", viaFallback: false, start: now.addingTimeInterval(-61),
              download: 3_100_000, upload: 120_000, downRate: 88_000, upRate: 4_000),
    ]
    return TrafficMonitor(preview: conns)
}

/// Two fictitious sessions in a temporary folder.
func sampleLogs() -> LogStore {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("sr-snapshot-logs-\(UUID().uuidString)")
    let dir = base.appendingPathComponent(SessionLogFormat.unindexed)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let now = Date()
    let live = """
    # Silent Route session · profile: Home
    2026-10-14 12:03:09 [helper] VPN turned on
    2026-10-14 12:03:11 [helper] connected
    +0000 2026-10-14 12:40:02 WARN inbound/tun[tun-in]: link icmp connection from 172.19.0.5 to 192.0.2.1: icmp is not supported
    2026-10-14 13:10:44 [helper] the Mac woke from sleep
    +0000 2026-10-14 12:52:17 ERROR [2323960577 20m1s] connection: connection upload closed: stream 3852 canceled by remote with error code 0
    +0000 2026-10-14 13:10:45 ERROR connection: open connection to 198.51.100.7:8000 using outbound/socks: i/o timeout
    2026-10-14 13:10:51 [helper] route “Streaming”: now through “Netherlands”
    2026-10-14 13:11:20 [helper] route “Streaming”: now through “Backup Proxy”

    """
    let old = "# Silent Route session · profile: Work\n2026-10-13 09:00:00 [helper] VPN turned on\n2026-10-13 11:30:00 [helper] session ended: turned off\n"
    try? live.write(to: dir.appendingPathComponent(SessionLogFormat.fileName(for: now.addingTimeInterval(-4330))), atomically: true, encoding: .utf8)
    try? old.write(to: dir.appendingPathComponent(SessionLogFormat.fileName(for: now.addingTimeInterval(-90_000))), atomically: true, encoding: .utf8)
    return LogStore(base: base)
}

// MARK: Rendering

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/snapshots")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

@MainActor
func render<V: View>(_ name: String, size: CGSize? = nil, _ view: V) {
    for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = SnapshotWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        let s = size ?? host.fittingSize
        window.setContentSize(s)
        host.frame = CGRect(origin: .zero, size: s)
        // On screen (far off it), so it is drawn as the key window.
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI settle (async layout, .task, onAppear).
        for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        host.cacheDisplay(in: host.bounds, to: rep)
        let url = out.appendingPathComponent("\(name)-\(suffix).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print(url.path)
    }
}

/// A whole window, toolbar included, as the app hosts it.
@MainActor
func renderWindow<V: View>(_ name: String, size: CGSize, then step: (@MainActor () -> Void)? = nil, _ view: V) {
    for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let host = NSHostingController(rootView: view)
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFront(nil)
        for _ in 0..<12 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if let step {
            step()
            for _ in 0..<12 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        guard let frame = window.contentView?.superview,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { continue }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let url = out.appendingPathComponent("\(name)-\(suffix).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print(url.path)
        window.orderOut(nil)
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)

    render("menu-off", MenuBarHeader(model: model()))
    // Just clicked on, then coming up: the switch is on at once, grey
    // until the tunnel is up.
    let pressed = model()
    pressed.switchTarget = true
    render("menu-pressed", MenuBarHeader(model: pressed))
    let starting = model(.ready, VPNStatus(phase: .connecting, killSwitchOn: true))
    starting.switchTarget = true
    render("menu-connecting", MenuBarHeader(model: starting))
    render("card-off", size: CGSize(width: 240, height: 140), ConnectionCard(model: model(.ready)).padding(8))
    render("card-connecting", size: CGSize(width: 240, height: 140), ConnectionCard(model: starting).padding(8))
    render("card-connected", size: CGSize(width: 240, height: 140), ConnectionCard(model: model(.ready, connected, speed: speed)).padding(8))
    render("menu-connected", MenuBarHeader(model: model(.ready, connected, speed: speed)))
    render("menu-reconnecting", MenuBarHeader(model: model(.ready, reconnecting)))
    render("menu-checking", MenuBarHeader(model: model(.ready, VPNStatus(phase: .connected, connectedSince: Date(),
                                                                         killSwitchOn: true, checkingServers: true))))
    var degraded = connected
    degraded.routes = [RouteState(id: home.defaultRoute.id, via: .server(lv.id), first: nl.id),
                       RouteState(id: ai.id, via: .server(de.id), first: de.id)]
    render("menu-degraded", MenuBarHeader(model: model(.ready, degraded, speed: speed)))
    render("menu-not-installed", MenuBarHeader(model: model(.notInstalled)))

    let win = CGSize(width: 1000, height: 700)
    render("window-routes", size: win, MainWindow(model: model(.ready, connected, speed: speed), selection: home.id))
    render("logs", size: CGSize(width: 900, height: 420), LogsView(model: model(.ready, connected), store: sampleLogs()))
    renderWindow("full-routes", size: win, MainWindow(model: model(.ready, connected, speed: speed), selection: home.id))
    // Unsaved changes: Save prominent, "Edited" in the sidebar, the notice.
    let editing = model(.ready, connected, speed: speed)
    var homeEdited = home
    homeEdited.routes.removeLast()
    editing.edit(homeEdited)
    renderWindow("full-routes-edited", size: win, MainWindow(model: editing, selection: home.id))
    renderWindow("full-monitor", size: win, MainWindow(model: model(.ready, connected, speed: speed), monitor: sampleMonitor()))
    renderWindow("full-monitor-then-profile", size: win, then: { WindowCommand.showActiveProfile.post() },
                 MainWindow(model: model(.ready, connected, speed: speed), monitor: sampleMonitor()))
    renderWindow("full-settings", size: CGSize(width: 600, height: 480), SettingsView(model: model(.ready, connected)))
    // Pinned: an app with traffic, and a site nothing goes to now.
    var pins = MonitorPins()
    pins.apps.pin(TrafficMonitor.app("/usr/bin/curl"))
    pins.destinations.pin(.init(app: TrafficMonitor.app("/Applications/Telegram.app/Contents/MacOS/Telegram"), host: "web.telegram.org"))
    pins.save()
    defer { UserDefaults.standard.removeObject(forKey: MonitorPins.defaultsKey) }
    renderWindow("full-monitor-pinned", size: win, MainWindow(model: model(.ready, connected, speed: speed), monitor: sampleMonitor()))
    render("monitor-connections-pinned", size: CGSize(width: 820, height: 560),
           MonitorView(model: model(.ready, connected, speed: speed), monitor: sampleMonitor(), mode: .connections))
    render("add-to-route-site", AddToRouteSheet(model: model(.ready, connected),
        subject: RouteSubject(app: TrafficMonitor.app("/Applications/Safari.app/Contents/MacOS/Safari"), host: "rr3.googlevideo.com")))
    render("add-to-route-app", AddToRouteSheet(model: model(.ready, connected),
        subject: RouteSubject(app: TrafficMonitor.app("/Applications/Telegram.app/Contents/MacOS/Telegram"))))
    render("window-monitor", size: win, MainWindow(model: model(.ready, connected, speed: speed), monitor: sampleMonitor()))
    for section in [ProfileEditor.Section.servers, .dns, .network] {
        render("editor-\(section)", size: CGSize(width: 760, height: 640),
               ProfileEditor(model: model(.ready, connected), saved: home, section: section))
    }
    // A wide window: the page takes its width.
    render("editor-routes-wide", size: CGSize(width: 1200, height: 640),
           ProfileEditor(model: model(.ready, connected), saved: home, section: .routes))
    render("server-library", size: CGSize(width: 900, height: 520), ServerLibraryView(model: model(.ready, connected)))
    renderWindow("full-server-library", size: win, MainWindow(model: model(.ready, connected), showServers: true))
    // Check All with more servers than run at once: some wait their turn.
    let checking = model(.ready, connected)
    let many = (1...6).map { i in Tunnel(name: "Server \(i)", server: Endpoint(host: "s\(i).example.org", port: 443),
                                         proto: .proxy(Proxy(kind: .socks5))) }
    checking.serverChecks.checkAll(many) { _ in try await Task.sleep(for: .seconds(3600)); throw CancellationError() }
    var manyProfile = home
    manyProfile.tunnels = many
    render("editor-servers-checking", size: CGSize(width: 760, height: 640),
           ProfileEditor(model: checking, saved: manyProfile, section: .servers))
    render("editor-empty", size: CGSize(width: 760, height: 480), ProfileEditor(model: model(), saved: empty))
    render("window-not-installed", size: win, MainWindow(model: model(.notInstalled, VPNStatus(phase: .off), ProfileLibrary())))
    render("add-tunnel", AddServerSheet(draft: ServerDraft(de), isNew: false, profile: home) { _ in })
    render("add-proxy", AddServerSheet(draft: ServerDraft(kind: .proxy), isNew: true, profile: home) { _ in })
    // The fields each protocol has of its own.
    for (name, link) in [
        ("add-shadowsocks", "ss://YWVzLTI1Ni1nY206c2VjcmV0@203.0.113.5:8388?plugin=obfs-local%3Bobfs%3Dhttp#Shadowsocks"),
        ("add-hysteria2", "hysteria2://pass@example.com:443?upmbps=50&downmbps=200#Hysteria2"),
        ("add-vmess", "vmess://" + Data(#"{"ps":"VMess","add":"example.com","port":"443","id":"1b2c3d4e-0000-4000-8000-123456789abc","aid":"64","tls":"tls"}"#.utf8).base64EncodedString()),
    ] {
        if let t = try? LinkParser.parse(link).tunnel {
            render(name, AddServerSheet(draft: ServerDraft(t), isNew: false, profile: home) { _ in })
        }
    }
    render("settings", SettingsView(model: model(.ready, connected)))
    render("update-helper", UpdateWindowView(updater: .preview(stage: .helper, step: "Updating the helper — enter your password if macOS asks…"),
                                             model: model(.ready, connected)))
    render("update-failed", UpdateWindowView(updater: .preview(failure: "the new helper does not answer — restoring the previous version"),
                                             model: model(.ready, connected)))
    render("update-resuming", UpdateWindowView(updater: .preview(resuming: true), model: model(.ready, reconnecting)))
    render("route-editor", RouteEditor(route: streaming, profile: home, isNew: false, isDefault: false) { _ in })
    var apple = streaming
    apple.conditions.apps = [.safari, .webKitNetworking]
    apple.target = .direct
    var lan = streaming
    lan.conditions.destinations = [.localNetwork, .domainSuffix("nas.example")]
    render("route-editor-lan", RouteEditor(route: lan, profile: home, isNew: false, isDefault: false) { _ in })
    var mixed = streaming
    mixed.conditions.apps = [.bundle(path: "/Applications/Safari.app")]
    render("route-editor-mixed", RouteEditor(route: mixed, profile: home, isNew: false, isDefault: false) { _ in })
    render("route-editor-apple", RouteEditor(route: apple, profile: home, isNew: false, isDefault: false) { _ in })
}
