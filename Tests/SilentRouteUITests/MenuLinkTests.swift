import AppKit
import Darwin
import Foundation
import Observation
import Testing
@testable import SilentRouteUI
import VPNCore
import VPNIPC

/// Records what arrives on a link.
@MainActor private final class Inbox {
    var messages: [MenuMessage] = []
    var closed = 0
}

/// A helper that must not be asked anything: the agent's model never is.
private final class Recorder: HelperBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [IPC.Request] = []
    var requests: [IPC.Request] { lock.withLock { sent } }
    var isInstalled: Bool { true }
    func send(_ request: IPC.Request) async throws -> IPC.Response {
        lock.withLock { sent.append(request) }
        return IPC.Response()
    }
}

@MainActor
private func waitUntil(_ seconds: Double = 5, _ done: () -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
}

private func frame(_ m: MenuMessage) throws -> Data {
    let body = try JSONEncoder().encode(m)
    var length = UInt32(body.count).bigEndian
    var d = Data(bytes: &length, count: 4)
    d.append(body)
    return d
}

private func writeAll(_ fd: Int32, _ d: Data) {
    d.withUnsafeBytes { raw in
        var done = 0
        while done < raw.count {
            let n = write(fd, raw.baseAddress! + done, raw.count - done)
            guard n > 0 else { return }
            done += n
        }
    }
}

private func library(profiles: Int, tunnels: Int) -> ProfileLibrary {
    let ps = (0..<profiles).map { i in
        Profile.example(name: "Profile \(i)", tunnels: (0..<tunnels).map { j in
            Tunnel(name: "Server \(i)-\(j)", server: Endpoint(host: "s\(j).example.org", port: 443),
                   proto: .hysteria2(Hysteria2(password: "p", tls: TLS(serverName: "s\(j).example.org"))))
        })
    }
    return ProfileLibrary(profiles: ps, activeID: ps.first?.id)
}

/// The link between the app and its menu bar agent: messages arrive whole
/// and in order however the bytes come, and anything that is not a message
/// from the other side ends the link instead of being acted on.
@MainActor @Suite(.serialized) struct MenuLinkTests {
    private func linkPair() throws -> (MenuLink, Inbox, MenuLink, Inbox) {
        let (a, b) = try #require(MenuLink.socketPair())
        let ia = Inbox(), ib = Inbox()
        let la = MenuLink(fd: a, received: { ia.messages.append($0) }, closed: { ia.closed += 1 })
        let lb = MenuLink(fd: b, received: { ib.messages.append($0) }, closed: { ib.closed += 1 })
        return (la, ia, lb, ib)
    }

    /// A link on one end; the other end raw, to write bytes as they come.
    private func rawPair() throws -> (MenuLink, Inbox, Int32) {
        let (a, b) = try #require(MenuLink.socketPair())
        let inbox = Inbox()
        let link = MenuLink(fd: a, received: { inbox.messages.append($0) }, closed: { inbox.closed += 1 })
        return (link, inbox, b)
    }

    @Test func messagesArriveInOrderBothWays() async throws {
        let (a, ia, b, ib) = try linkPair()
        let id = UUID()
        let toB: [MenuMessage] = [.closeMenu, .action(.setOn(true)), .action(.activate(id)), .ready]
        let toA: [MenuMessage] = [.ready, .action(.quit), .action(.installUpdate)]
        for m in toB { a.send(m) }
        for m in toA { b.send(m) }
        await waitUntil { ib.messages.count == toB.count && ia.messages.count == toA.count }
        #expect(ib.messages == toB)
        #expect(ia.messages == toA)
        #expect(ia.closed == 0 && ib.closed == 0)
        a.close()
        await waitUntil { ia.closed == 1 && ib.closed == 1 }
        #expect(ia.closed == 1 && ib.closed == 1)
    }

    /// Larger than a socket's buffer many times over: written in pieces,
    /// read in pieces, put back together.
    @Test func aLargeLibraryArrivesWhole() async throws {
        let (a, ia, b, ib) = try linkPair()
        let lib = library(profiles: 200, tunnels: 20)
        var mirror = MenuMirror.sample
        mirror.library = lib
        let size = try JSONEncoder().encode(MenuMessage.mirror(mirror)).count
        #expect(size > 1_000_000)
        a.send(.mirror(mirror))
        a.send(.closeMenu)
        await waitUntil(10) { ib.messages.count == 2 }
        #expect(ib.messages == [.mirror(mirror), .closeMenu])
        #expect(ia.closed == 0)
        a.close()
        _ = b
    }

    @Test func aMessageInPiecesIsReadOnce() async throws {
        let (link, inbox, raw) = try rawPair()
        defer { close(raw) }
        let bytes = try frame(.action(.emergencyRestore))
        for b in bytes {
            writeAll(raw, Data([b]))
            try await Task.sleep(for: .milliseconds(1))
        }
        await waitUntil { inbox.messages.count == 1 }
        #expect(inbox.messages == [.action(.emergencyRestore)])
        #expect(inbox.closed == 0)
        _ = link
    }

    @Test func messagesInOneWriteAreReadApart() async throws {
        let (link, inbox, raw) = try rawPair()
        defer { close(raw) }
        writeAll(raw, try frame(.ready) + frame(.action(.openMain)) + frame(.closeMenu))
        await waitUntil { inbox.messages.count == 3 }
        #expect(inbox.messages == [.ready, .action(.openMain), .closeMenu])
        _ = link
    }

    @Test func anOversizedLengthEndsTheLink() async throws {
        let (link, inbox, raw) = try rawPair()
        defer { close(raw) }
        writeAll(raw, Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data(repeating: 0x41, count: 100))
        await waitUntil { inbox.closed == 1 }
        #expect(inbox.closed == 1)
        #expect(inbox.messages.isEmpty)
        _ = link
    }

    @Test func anUnreadableMessageEndsTheLink() async throws {
        let (link, inbox, raw) = try rawPair()
        defer { close(raw) }
        let junk = Data("{\"action\":{\"_0\":{\"formatDisk\":{}}}}".utf8)
        var length = UInt32(junk.count).bigEndian
        writeAll(raw, try frame(.ready) + Data(bytes: &length, count: 4) + junk + frame(.action(.quit)))
        await waitUntil { inbox.closed == 1 }
        // What came before it counts; nothing after it is read.
        #expect(inbox.messages == [.ready])
        #expect(inbox.closed == 1)
        _ = link
    }

    @Test func theOtherSideGoingEndsTheLinkOnce() async throws {
        let (link, inbox, raw) = try rawPair()
        close(raw)
        await waitUntil { inbox.closed == 1 }
        // Sending into a closed link is harmless and says nothing more.
        link.send(.closeMenu)
        link.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(inbox.closed == 1)
    }

    @Test func aHalfMessageBeforeTheEndIsDropped() async throws {
        let (link, inbox, raw) = try rawPair()
        let bytes = try frame(.action(.quit))
        writeAll(raw, bytes.prefix(bytes.count - 3))
        close(raw)
        await waitUntil { inbox.closed == 1 }
        #expect(inbox.messages.isEmpty)
        _ = link
    }
}

/// The host's tunables, put back after a test.
@MainActor enum HostSettings {
    static func save() -> @MainActor () -> Void {
        let own = MenuAgentHost.makesOwnItem, ready = MenuAgentHost.readyTimeout
        let interval = MenuAgentHost.pingInterval, missed = MenuAgentHost.missedPings
        let retry = MenuAgentHost.retryAfter, session = MenuAgentHost.afterSessionEnd
        MenuAgentHost.makesOwnItem = false
        return {
            MenuAgentHost.makesOwnItem = own
            MenuAgentHost.readyTimeout = ready
            MenuAgentHost.pingInterval = interval
            MenuAgentHost.missedPings = missed
            MenuAgentHost.retryAfter = retry
            MenuAgentHost.afterSessionEnd = session
        }
    }
}

extension MenuMirror {
    static var sample: MenuMirror {
        MenuMirror(helper: .ready, helperVersion: "1", status: VPNStatus(phase: .off), activeProfile: nil,
                   otherUsersVPN: false, library: ProfileLibrary(), speed: nil, sessionBytes: nil, uptimeSince: nil,
                   switchTarget: nil, busy: false, notice: nil, update: .init(), unsaved: [])
    }
}

/// The agent's model shows what the app's does, and hands every action to
/// the app instead of doing it.
@MainActor @Suite struct MenuMirrorTests {
    private func connectedApp() -> AppModel {
        let home = Profile.example(name: "Home", tunnels: [
            Tunnel(name: "Netherlands", server: Endpoint(host: "nl.example.org", port: 443),
                   proto: .hysteria2(Hysteria2(password: "p", tls: TLS(serverName: "nl.example.org")))),
        ])
        let work = Profile.example(name: "Work")
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let status = VPNStatus(phase: .connected, connectedSince: since, sessionSince: since, killSwitchOn: true)
        return AppModel(preview: Recorder(), helper: .ready, status: status,
                        library: ProfileLibrary(profiles: [home, work], activeID: home.id),
                        speed: Speed(down: 1000, up: 10), session: Speed(down: 5000, up: 50),
                        notice: .init("Imported", isError: false))
    }

    private func agent() -> (AppModel, Recorder) {
        let r = Recorder()
        let m = AppModel(backend: r)
        m.forward = { _ in }
        return (m, r)
    }

    @Test func theAgentShowsWhatTheAppShows() throws {
        let app = connectedApp()
        let (agent, _) = agent()
        // Through the link's encoding, as it travels.
        let data = try JSONEncoder().encode(MenuMessage.mirror(app.menuMirror))
        guard case .mirror(let m) = try JSONDecoder().decode(MenuMessage.self, from: data) else {
            Issue.record("not a mirror")
            return
        }
        agent.mirror(m)
        #expect(agent.statusSymbol == app.statusSymbol)
        #expect(agent.statusIconTint == app.statusIconTint)
        #expect(agent.look.title == app.look.title)
        #expect(agent.look.detail == app.look.detail)
        #expect(agent.switchShowsOn == app.switchShowsOn)
        #expect(agent.switchIsLit == app.switchIsLit)
        #expect(agent.switchTakesClicks == app.switchTakesClicks)
        #expect(agent.showsTraffic == app.showsTraffic)
        #expect(agent.uptimeSince == app.uptimeSince)
        #expect(agent.speed == app.speed)
        #expect(agent.sessionBytes == app.sessionBytes)
        #expect(agent.notice == app.notice)
        #expect(agent.library == app.library)
        #expect(agent.canTurnOff == app.canTurnOff)
        #expect(agent.helperOutdated == app.helperOutdated)
        #expect(agent.menuMirror.status == app.status)
    }

    @Test func theSameStateAgainChangesNothing() {
        let app = connectedApp()
        let (agent, _) = agent()
        agent.mirror(app.menuMirror)
        final class Flag: @unchecked Sendable { var on = false }
        let changed = Flag()
        withObservationTracking {
            _ = (agent.status, agent.library, agent.notice, agent.busy, agent.speed, agent.helper,
                 agent.switchTarget, agent.uptimeSince, agent.menuUpdate)
        } onChange: {
            changed.on = true
        }
        agent.mirror(app.menuMirror)
        #expect(!changed.on)
        var m = app.menuMirror
        m.speed = Speed(down: 1, up: 1)
        agent.mirror(m)
        #expect(changed.on)
    }

    @Test func theAgentsActionsGoToTheApp() async {
        let app = connectedApp()
        let (agent, helper) = agent()
        var sent: [MenuAction] = []
        agent.forward = { sent.append($0) }
        agent.mirror(app.menuMirror)
        let work = app.library.profiles[1].id
        await agent.setOn(false)
        #expect(agent.switchTarget == false)
        await agent.activate(work)
        // Already the active one: nothing to do, here or there.
        await agent.activate(app.library.profiles[0].id)
        await agent.installHelper()
        #expect(sent == [.setOn(false), .activate(work), .installHelper])
        #expect(helper.requests.isEmpty)
    }

    /// The library goes once, and again only when it changes; the agent
    /// keeps the last one meanwhile.
    @Test func theLibraryGoesOnlyWhenItChanges() {
        let app = connectedApp()
        let (agent, _) = agent()
        var last: ProfileLibrary?
        let first = MenuAgentHost.outgoing(app.menuMirror, lastLibrary: &last)
        #expect(first.library == app.library)
        agent.mirror(first)
        var m = app.menuMirror
        m.speed = Speed(down: 7, up: 7)
        let second = MenuAgentHost.outgoing(m, lastLibrary: &last)
        #expect(second.library == nil)
        agent.mirror(second)
        #expect(agent.library == app.library)
        #expect(agent.speed == Speed(down: 7, up: 7))
        m.library?.profiles[1].name = "Office"
        let third = MenuAgentHost.outgoing(m, lastLibrary: &last)
        #expect(third.library?.profiles[1].name == "Office")
        agent.mirror(third)
        #expect(agent.library.profiles[1].name == "Office")
    }

    /// A state the app sent before taking the agent's last click leaves
    /// the switch where the click put it; one sent after, as the app says.
    @Test func aStaleStateDoesNotUndoAClick() {
        var m = MenuMirror.sample
        m.switchTarget = nil
        m.actionsHandled = 2
        #expect(m.keepingClicks(sent: 3, local: true).switchTarget == true)
        #expect(m.keepingClicks(sent: 2, local: true).switchTarget == nil)
        m.actionsHandled = 3
        m.switchTarget = true
        #expect(m.keepingClicks(sent: 3, local: false).switchTarget == true)
    }

    @Test func theUpdateLineIsTheAppsInTheAgent() {
        let (agent, _) = agent()
        var m = MenuMirror.sample
        m.update = .init(available: "9.9.9")
        agent.mirror(m)
        #expect(agent.menuUpdate == .init(available: "9.9.9"))
        m.update = .init(installing: "Downloading…")
        agent.mirror(m)
        #expect(agent.menuUpdate == .init(installing: "Downloading…"))
    }

    @Test func unsavedProfilesTravel() {
        let app = connectedApp()
        let home = app.library.profiles[0]
        var edited = home
        edited.name = "Home (edited)"
        app.drafts[home.id] = edited
        #expect(app.menuMirror.unsaved == [home.id])
    }

    /// The agent hands the focus to the app only for what shows a window
    /// or an alert there; a switch flipped in the menu leaves it alone.
    @Test func whatBringsTheAppForward() {
        let a = UUID(), b = UUID()
        var unsaved: [UUID] = []
        func forward(_ x: MenuAction) -> Bool { x.bringsAppForward(unsaved: unsaved, active: a) }
        for action in [MenuAction.openMain, .emergencyRestore, .quit, .installUpdate, .captiveLogin] {
            #expect(forward(action))
        }
        #expect(!forward(.installHelper))
        #expect(!forward(.setOn(true)))
        #expect(!forward(.setOn(false)))
        #expect(!forward(.activate(b)))
        // Unsaved changes: the app asks about them first.
        unsaved = [a, b]
        #expect(forward(.setOn(true)))
        #expect(!forward(.setOn(false)))
        #expect(forward(.activate(b)))
        unsaved = [b]
        #expect(!forward(.setOn(true)))
        #expect(!MenuAction.setOn(true).bringsAppForward(unsaved: [a], active: nil))
    }
}

/// The menu's items do what they say through the one channel — the same
/// in the app and in the agent.
@MainActor @Suite struct StatusMenuActionTests {
    private func menu(_ m: MenuMirror) -> (StatusMenu, AppModel, () -> [MenuAction]) {
        let model = AppModel(backend: Recorder())
        var sent: [MenuAction] = []
        model.forward = { sent.append($0) }
        model.mirror(m)
        let menu = StatusMenu(model: model) { sent.append($0) }
        return (menu, model, { sent })
    }

    private func click(_ menu: NSMenu, _ title: String) throws {
        let i = try #require(menu.items.firstIndex { $0.title == title }, "no \(title)")
        menu.performActionForItem(at: i)
    }

    private func sample() -> MenuMirror {
        var m = MenuMirror.sample
        let a = Profile(name: "Home"), b = Profile(name: "Work")
        m.library = ProfileLibrary(profiles: [a, b], activeID: a.id)
        m.status = VPNStatus(phase: .connected, connectedSince: Date(), killSwitchOn: true)
        return m
    }

    @Test func eachItemAsksTheAppForWhatItSays() throws {
        var m = sample()
        m.update = .init(available: "9.9.9")
        m.status.captivePortal = true
        let (menu, _, sent) = menu(m)
        try click(menu.menu, "Open Silent Route")
        try click(menu.menu, "Emergency Restore…")
        try click(menu.menu, "Update to 9.9.9…")
        try click(menu.menu, "Open Login Page…")
        #expect(sent() == [.openMain, .emergencyRestore, .installUpdate, .captiveLogin])
        let quit = try #require(menu.menu.items.first { $0.keyEquivalent == "q" })
        menu.menu.performActionForItem(at: menu.menu.index(of: quit))
        #expect(sent().last == .quit)
    }

    @Test func aProfileFromTheSubmenu() async throws {
        let m = sample()
        let (menu, _, sent) = menu(m)
        let profiles = try #require(menu.menu.items.first { $0.title.hasPrefix("Profile: ") }?.submenu)
        let work = try #require(profiles.items.firstIndex { $0.title == "Work" })
        profiles.performActionForItem(at: work)
        await waitUntil { !sent().isEmpty }
        #expect(sent() == [.activate(m.library!.profiles[1].id)])
    }

    @Test func noProfilesOpensTheWindowToCreateOne() throws {
        var m = MenuMirror.sample
        m.library = ProfileLibrary()
        let (menu, _, sent) = menu(m)
        try click(menu.menu, "Create Profile…")
        #expect(sent() == [.openMain])
    }

    @Test func aMissingHelperIsInstalledThroughTheApp() async throws {
        var m = MenuMirror.sample
        m.helper = .notInstalled
        let (menu, _, sent) = menu(m)
        try click(menu.menu, "Install Helper…")
        await waitUntil { !sent().isEmpty }
        #expect(sent() == [.installHelper])
    }
}

/// The app's side: starts the agent, takes its clicks, starts it again when
/// it ends, and after too many endings shows the item itself.
@MainActor @Suite(.serialized) struct MenuAgentHostTests {
    /// A stand-in agent: a shell script that writes `messages` to the app
    /// and then waits for the link to close (or exits at once).
    private func script(_ messages: [MenuMessage], thenExit: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sr-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bytes = try messages.map(frame).reduce(Data(), +)
        let url = dir.appendingPathComponent("agent")
        let body = """
        #!/bin/sh
        # The link is standard input; in the pipe below, 0 is the pipe.
        exec 3<&0
        printf '%s' '\(bytes.base64EncodedString())' | /usr/bin/base64 -D >&3
        \(thenExit ? "exit 0" : "exec /bin/cat > /dev/null")
        """
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func model() -> AppModel {
        AppModel(preview: Recorder(), helper: .ready, status: VPNStatus(phase: .off),
                 library: ProfileLibrary(profiles: [Profile(name: "Home")]))
    }

    private func isRunning(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    @Test func anAgentThatIsUpTakesClicksAndEndsWithTheApp() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        let agent = try script([.ready, .action(.openMain), .action(.setOn(true))])
        var done: [MenuAction] = []
        let host = MenuAgentHost(model: model()) { done.append($0) }
        host.start(agent: agent)
        await waitUntil { host.agentIsUp && done.count == 2 }
        #expect(host.agentIsUp)
        #expect(done == [.openMain, .setOn(true)])
        #expect(!host.gaveUp)
        let pid = try #require(host.agentPID)
        host.stop()
        await waitUntil { !isRunning(pid) }
        #expect(!isRunning(pid))
    }

    @Test func anAgentThatEndsIsStartedAgain() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([.ready]))
        await waitUntil { host.agentIsUp }
        let first = try #require(host.agentPID)
        kill(first, SIGKILL)
        await waitUntil { host.agentIsUp && host.agentPID != first }
        #expect(host.agentIsUp)
        #expect(host.agentPID != first)
        #expect(!host.gaveUp)
        host.stop()
    }

    @Test func anAgentThatKeepsEndingGivesWayToTheAppsOwnItem() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([], thenExit: true))
        await waitUntil(10) { host.gaveUp }
        #expect(host.gaveUp)
        #expect(!host.agentIsUp)
        // And it stays given up: no agent is started behind it.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(host.agentPID == nil)
        host.stop()
    }

    @Test func anAgentThatNeverShowsItsItemIsReplaced() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        MenuAgentHost.readyTimeout = .milliseconds(200)
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([]))
        await waitUntil { host.agentPID != nil }
        let first = try #require(host.agentPID)
        await waitUntil { !isRunning(first) }
        // Put an end to, not left behind.
        #expect(!isRunning(first))
        await waitUntil(10) { host.gaveUp }
        #expect(host.gaveUp)
        host.stop()
    }

    @Test func clicksFromAnEarlierAgentAreNotActedOn() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        var done: [MenuAction] = []
        let host = MenuAgentHost(model: model()) { done.append($0) }
        host.start(agent: try script([.ready]))
        await waitUntil { host.agentIsUp }
        host.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(done.isEmpty)
        #expect(!host.gaveUp)
    }

    /// An agent whose main thread hangs still has its socket read; it is
    /// found out by not answering, and replaced.
    @Test func anAgentThatStopsAnsweringIsReplaced() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        MenuAgentHost.pingInterval = .milliseconds(100)
        MenuAgentHost.missedPings = 3
        let host = MenuAgentHost(model: model()) { _ in }
        // Says it is ready, then never answers a ping.
        host.start(agent: try script([.ready]))
        await waitUntil { host.agentIsUp }
        let first = try #require(host.agentPID)
        await waitUntil { host.agentPID != first && host.agentPID != nil }
        #expect(!isRunning(first))
        #expect(host.agentPID != first)
        host.stop()
    }

    /// Logout: the agent says the system asked it to quit, and is not
    /// started again — unless the app is still here after it.
    @Test func atLogoutTheAgentIsNotStartedAgain() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        MenuAgentHost.afterSessionEnd = .milliseconds(800)
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([.ready, .quitting(system: true)], thenExit: true))
        await waitUntil { host.agentPID == nil }
        try await Task.sleep(for: .milliseconds(400))
        #expect(host.agentPID == nil)
        #expect(!host.gaveUp)
        // Still here: the logout did not happen; the agent comes back.
        await waitUntil { host.agentPID != nil }
        #expect(host.agentPID != nil)
        host.stop()
    }

    @Test func aCancelledQuitBringsTheAgentBackAtOnce() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        MenuAgentHost.afterSessionEnd = .seconds(600)
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([.ready, .quitting(system: true)], thenExit: true))
        await waitUntil { host.agentPID == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.agentPID == nil)
        host.quitCancelled()
        #expect(host.agentPID != nil)
        host.stop()
    }

    /// Quit from Activity Monitor: started again, never counted towards
    /// giving up.
    @Test func anAgentQuitByHandIsStartedAgainWithoutGivingUp() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([.ready, .quitting(system: false)], thenExit: true))
        try await Task.sleep(for: .milliseconds(4500))
        #expect(!host.gaveUp)
        host.stop()
    }

    @Test func afterGivingUpTheAgentIsTriedAgain() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        MenuAgentHost.retryAfter = .milliseconds(300)
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([], thenExit: true))
        await waitUntil(10) { host.gaveUp }
        // Tried again, and given up again: the script never gets ready.
        var started = false
        for _ in 0..<200 where !started {
            started = host.agentPID != nil
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(started)
        host.stop()
    }

    /// Each click is acknowledged with the state, even when nothing the
    /// agent shows changed — so its switch never waits on a stale one.
    @Test func clicksAreAcknowledged() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        // A stand-in agent that clicks twice and keeps what the app sends.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sr-relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("received")
        let bytes = try [MenuMessage.ready, .action(.openMain), .action(.openMain)].map(frame).reduce(Data(), +)
        let url = dir.appendingPathComponent("agent")
        try """
        #!/bin/sh
        exec 3<&0
        printf '%s' '\(bytes.base64EncodedString())' | /usr/bin/base64 -D >&3
        exec /bin/cat > '\(out.path)'
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: url)
        await waitUntil { host.agentIsUp }
        try await Task.sleep(for: .milliseconds(300))
        host.stop()
        try await Task.sleep(for: .milliseconds(200))
        // Read back what the app sent: the counts of clicks taken.
        var data = try Data(contentsOf: out)
        var counts: [Int] = []
        while data.count >= 4 {
            let n = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            let body = data.subdata(in: data.startIndex + 4 ..< data.startIndex + 4 + n)
            data.removeSubrange(data.startIndex ..< data.startIndex + 4 + n)
            if case .mirror(let m) = try JSONDecoder().decode(MenuMessage.self, from: body) { counts.append(m.actionsHandled) }
        }
        #expect(counts.first == 0)
        #expect(counts.last == 2)
        #expect(counts.contains(1))
    }

    /// An agent that answers its pings is left alone, however long.
    @Test func anAgentThatAnswersIsKept() async throws {
        let restore = HostSettings.save()
        defer { restore() }
        MenuAgentHost.pingInterval = .milliseconds(50)
        MenuAgentHost.missedPings = 2
        // Answers pings 1…60 ahead of time: the link reads them in order.
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: try script([.ready] + (1...60).map { MenuMessage.pong($0) }))
        await waitUntil { host.agentIsUp }
        let pid = try #require(host.agentPID)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(host.agentPID == pid)
        #expect(host.agentIsUp)
        host.stop()
    }

    /// The app was replaced on disk while running: an agent of another
    /// build is not started against it.
    @Test func anAgentOfAnotherBuildIsNotStarted() throws {
        let restore = HostSettings.save()
        defer { restore() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sr-other-\(UUID().uuidString)/Menu.app/Contents")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "another-build"], format: .xml, options: 0)
        try plist.write(to: dir.appendingPathComponent("Info.plist"))
        let exe = dir.appendingPathComponent("MacOS/agent")
        #expect(MenuAgentHost.build(ofAgent: exe) == "another-build")
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: exe)
        #expect(host.gaveUp)
        #expect(host.agentPID == nil)
        host.stop()
    }

    @Test func noAgentInTheBundleMeansTheAppsOwnItem() {
        let restore = HostSettings.save()
        defer { restore() }
        let host = MenuAgentHost(model: model()) { _ in }
        host.start(agent: nil)
        #expect(host.gaveUp)
        host.stop()
    }
}
