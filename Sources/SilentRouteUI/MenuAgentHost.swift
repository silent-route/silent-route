import AppKit
import Foundation
import Observation
import OSLog
import VPNCore

/// The app's side of the menu bar agent (MenuLink.swift): starts it with
/// one end of a socket pair, sends it the state whenever that changes, and
/// does what its menu asks. An agent that ends by fault, or hangs, is
/// started again; one that keeps ending (or is not in the bundle: `swift
/// run`) gives way to an item of the app's own, as before there was an
/// agent, and is tried again a few minutes later.
@MainActor
public final class MenuAgentHost {
    private let model: AppModel
    private let perform: @MainActor (MenuAction) -> Void
    private var agent: URL?
    private var process: Process?
    private var link: MenuLink?
    /// Bumped with each agent: what an earlier one says or does is stale.
    private var generation = 0
    private var ready = false
    private var lastSent: MenuMirror?
    /// The library as last sent: sent again only when it changes.
    private var lastLibrary: ProfileLibrary?
    /// This agent's clicks taken so far (`MenuMirror.actionsHandled`).
    private var handled = 0
    /// The last ping sent and the last one answered.
    private var pinged = 0
    private var answered = 0
    /// The agent said it was asked to quit, and whether by the system.
    private var quitting: Bool?
    /// Logout, restart or shutdown under way: an agent that goes is not
    /// started again unless the app is still here after it.
    private var sessionEnding = false
    /// When agents ended by fault, for the last minute.
    private var endings: [Date] = []
    private var stopped = false
    /// The app's own item, when there is no agent.
    private var own: StatusItemController?

    /// More endings than this in a minute: the agent is given up on, for now.
    static let maxEndings = 3
    /// How long an agent has to put its item in the menu bar: long enough
    /// for a busy login.
    static var readyTimeout: Duration = .seconds(30)
    /// How often the agent is asked whether it is there, and how many
    /// pings in a row it may leave unanswered. Counted in pings, not in
    /// time, and on a clock that stops while the Mac sleeps: a wake is not
    /// taken for a hang.
    static var pingInterval: Duration = .seconds(5)
    static var missedPings = 4
    /// After giving up, when the agent is tried again.
    static var retryAfter: Duration = .seconds(300)
    /// After a session end that did not happen (the app is still running),
    /// when the agent comes back.
    static var afterSessionEnd: Duration = .seconds(60)
    /// Off in tests, which run in no app: the host only notes it gave up.
    static var makesOwnItem = true

    static let log = Logger(subsystem: "org.silentroute.app", category: "menu-link")

    /// This app's build, as it was when it started.
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

    public init(model: AppModel, perform: @escaping @MainActor (MenuAction) -> Void) {
        self.model = model
        self.perform = perform
    }

    /// The build of the agent on disk, from its Info.plist; nil when it has
    /// none (the tests' stand-ins).
    nonisolated static func build(ofAgent executable: URL) -> String? {
        let plist = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return dict["CFBundleVersion"] as? String
    }

    /// The agent's executable: the app in Contents/Helpers whose bundle id
    /// is the app's with ".menu".
    public nonisolated static var agentExecutable: URL? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        let apps = (try? FileManager.default.contentsOfDirectory(at: helpers, includingPropertiesForKeys: nil)) ?? []
        return apps.lazy.filter { $0.pathExtension == "app" }
            .compactMap(Bundle.init(url:))
            .first { $0.bundleIdentifier == id + ".menu" }?
            .executableURL
    }

    public func start(agent: URL? = MenuAgentHost.agentExecutable) {
        watchState()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // The quit choice, the theme, update checks: read by the agent
            // from the app's defaults; the menu's update line and the
            // uptime's start come in the state.
            MainActor.assumeIsolated { self?.sendState() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionWillEnd() }
        }
        guard let agent else { return useOwnItem("no menu bar agent in the bundle", retry: false) }
        self.agent = agent
        launch(agent)
    }

    /// The app quits: the agent goes with it (it would anyway, once the
    /// socket closes).
    public func stop() {
        stopped = true
        link?.close()
        process?.terminate()
    }

    /// Logout, restart or shutdown asked for. Still running a while later:
    /// it was cancelled (by another app, perhaps without asking this one).
    private func sessionWillEnd() {
        sessionEnding = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.afterSessionEnd, clock: .suspending)
            guard let self, self.sessionEnding else { return }
            self.sessionEnding = false
            if self.link == nil, !self.stopped, self.own == nil, let agent = self.agent { self.launch(agent) }
        }
    }

    /// The app said no to quitting (unsaved changes, or Cancel): a logout
    /// it was part of is not happening, and the agent comes back if it went.
    public func quitCancelled() {
        guard sessionEnding else { return }
        sessionEnding = false
        if link == nil, !stopped, let agent, own == nil { launch(agent) }
    }

    /// A window or an alert takes over: the menu closes, wherever it is.
    public func closeMenu() {
        link?.send(.closeMenu)
        own?.close()
    }

    // MARK: The agent

    private func launch(_ agent: URL) {
        // The app was replaced on disk while running (dragged over): its
        // agent is another build, which may not speak this one's messages.
        if let theirs = Self.build(ofAgent: agent), let build, theirs != build {
            return useOwnItem("the agent is build \(theirs), the app \(build): relaunch the app", retry: false)
        }
        generation += 1
        let mine = generation
        ready = false
        lastSent = nil
        lastLibrary = nil
        handled = 0
        quitting = nil
        pinged = 0
        answered = 0
        guard let (ours, theirs) = MenuLink.socketPair() else {
            return useOwnItem("no socket pair: \(errno)", retry: true)
        }
        let p = Process()
        p.executableURL = agent
        // The agent's end as its standard input; nothing else is passed on
        // (Process starts it with only 0, 1 and 2 open).
        p.standardInput = FileHandle(fileDescriptor: theirs, closeOnDealloc: false)
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        // Its link closing is what ends it here: the link hands over what
        // the agent said last (that it was asked to quit) before it closes.
        // The exit itself only in case the link does not close.
        p.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                self?.ended(mine, "exited with \(status)")
            }
        }
        do {
            try p.run()
        } catch {
            close(ours)
            close(theirs)
            return useOwnItem("the agent did not start: \(error.localizedDescription)", retry: true)
        }
        close(theirs)
        process = p
        link = MenuLink(fd: ours, received: { [weak self] m in self?.received(m, from: mine) },
                        closed: { [weak self] in self?.ended(mine, "the link closed") })
        sendState()
        Self.log.info("menu bar agent started, pid \(p.processIdentifier, privacy: .public)")
        Task { [weak self] in
            try? await Task.sleep(for: Self.readyTimeout, clock: .suspending)
            guard let self, self.generation == mine, !self.ready else { return }
            self.ended(mine, "no menu bar item in time")
        }
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.pingInterval, clock: .suspending)
                guard let self, self.generation == mine else { return }
                if self.pinged - self.answered >= Self.missedPings {
                    return self.ended(mine, "no answer to \(Self.missedPings) pings")
                }
                self.pinged += 1
                self.link?.send(.ping(self.pinged))
            }
        }
    }

    private func received(_ m: MenuMessage, from agent: Int) {
        guard agent == generation, !stopped else { return }
        switch m {
        case .ready:
            ready = true
            gaveUp = false
            own?.remove()
            own = nil
        case .pong(let n):
            answered = max(answered, n)
        case .quitting(let system):
            quitting = system
            if system { sessionEnding = true }
        case .action(let a):
            handled += 1
            perform(a)
            // Says it was taken, even when nothing it shows changed.
            sendState()
        case .mirror, .closeMenu, .ping:
            break
        }
    }

    /// The agent ended, or its link did, or it stopped answering: it is put
    /// an end to (whichever came first), and another started — unless the
    /// session is ending, or agents keep ending.
    private func ended(_ agent: Int, _ why: String) {
        guard agent == generation else { return }
        generation += 1
        ready = false
        link?.close()
        link = nil
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        guard !stopped, let url = self.agent else { return }
        if sessionEnding {
            // The app quits next, or the logout was cancelled — then the
            // app is still here a minute later, or says so (`quitCancelled`).
            Self.log.info("menu bar agent ended with the session: \(why, privacy: .public)")
            let next = generation
            Task { [weak self] in
                try? await Task.sleep(for: Self.afterSessionEnd, clock: .suspending)
                guard let self, self.generation == next, !self.stopped, self.link == nil else { return }
                self.sessionEnding = false
                self.launch(url)
            }
            return
        }
        Self.log.error("menu bar agent ended: \(why, privacy: .public)")
        // Quit from Activity Monitor: started again, but not counted as a fault.
        if quitting != false {
            let now = Date()
            endings = endings.filter { now.timeIntervalSince($0) < 60 } + [now]
        }
        guard endings.count < Self.maxEndings else {
            return useOwnItem("the menu bar agent keeps ending", retry: true)
        }
        let next = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.generation == next, !self.stopped else { return }
            self.launch(url)
        }
    }

    private func useOwnItem(_ why: String, retry: Bool) {
        Self.log.error("menu bar item in the app: \(why, privacy: .public)")
        gaveUp = true
        if own == nil, Self.makesOwnItem {
            own = StatusItemController(model: model, perform: perform)
        }
        guard retry, let url = agent else { return }
        let next = generation
        Task { [weak self] in
            try? await Task.sleep(for: Self.retryAfter, clock: .suspending)
            guard let self, self.generation == next, !self.stopped, self.link == nil else { return }
            self.endings = []
            self.launch(url)
        }
    }

    // MARK: State

    private func watchState() {
        withObservationTracking {
            _ = model.menuMirror
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.watchState()
                self?.sendState()
            }
        }
    }

    private func sendState() {
        guard let link else { return }
        var m = model.menuMirror
        m.actionsHandled = handled
        guard m != lastSent else { return }
        lastSent = m
        link.send(.mirror(Self.outgoing(m, lastLibrary: &lastLibrary)))
    }

    /// What goes to the agent: the state, with the library only when it is
    /// not the one sent last.
    static func outgoing(_ m: MenuMirror, lastLibrary: inout ProfileLibrary?) -> MenuMirror {
        var out = m
        if m.library == lastLibrary { out.library = nil } else { lastLibrary = m.library }
        return out
    }

    /// Whether an agent is up with its item in the menu bar.
    public var agentIsUp: Bool { ready && link != nil }
    /// Whether the app shows the item itself.
    public var usesOwnItem: Bool { own != nil }
    /// No agent for now: the item is the app's (`useOwnItem`).
    public private(set) var gaveUp = false
    /// The agent's process, while there is one.
    var agentPID: Int32? { process?.processIdentifier }
}
