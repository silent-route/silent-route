import AppKit
import Darwin
import SilentRouteUI
import VPNIPC

// Silent Route Menu: the menu bar item, in a process of its own — an agent
// app (LSUIElement), so macOS shows its menu over another app's full-screen
// window too, as it does the system's own items (see MenuLink.swift). Started
// by the app, with the link to it as standard input; it ends when the app
// does. Started any other way (from Finder), it ends at once.

/// The agent's model talks to no helper: it shows what the app sends.
struct NoHelper: HelperBackend {
    var isInstalled: Bool { true }
    var installs: Bool { false }
    func send(_ request: IPC.Request) async throws -> IPC.Response {
        throw AppModelUnavailable()
    }
}

struct AppModelUnavailable: Error {}

@MainActor
final class Agent: NSObject, NSApplicationDelegate {
    private let model = AppModel(backend: NoHelper())
    private var link: MenuLink?
    private var item: StatusItemController?
    /// Profiles with unsaved changes in the app, as it last said.
    private var unsaved: [UUID] = []
    /// Clicks sent to the app (`MenuMirror.keepingClicks`).
    private var sent = 0
    private var linkClosed = false
    /// The app that started this agent.
    private let app = NSRunningApplication(processIdentifier: getppid())

    func applicationDidFinishLaunching(_ notification: Notification) {
        var st = stat()
        guard fstat(0, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK, app != nil else {
            NSApp.terminate(nil)
            return
        }
        // The link on a descriptor of its own; standard input is nothing.
        let fd = dup(0)
        let null = open("/dev/null", O_RDONLY)
        if null >= 0 { dup2(null, 0); close(null) }
        // The settings are the app's: its bundle id is this one without ".menu".
        if let id = Bundle.main.bundleIdentifier, id.hasSuffix(".menu"),
           let defaults = UserDefaults(suiteName: String(id.dropLast(".menu".count))) {
            Preferences.store = defaults
        }
        Preferences.applyAppearance()
        model.forward = { [weak self] in self?.forward($0) }
        link = MenuLink(fd: fd, received: { [weak self] in self?.received($0) },
                        closed: { [weak self] in
                            self?.linkClosed = true
                            NSApp.terminate(nil)
                        })
    }

    /// Asked to quit — by logout, restart or shutdown, or from Activity
    /// Monitor: the app is told why first, so it does not take it for a
    /// fault (and, at logout, does not start another agent).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !linkClosed, let link else { return .terminateNow }
        // Only readable while the quit event is being handled.
        let system = Self.isSystemQuit
        link.send(.quitting(system: system)) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    static var isSystemQuit: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent,
              e.eventClass == kCoreEventClass, e.eventID == kAEQuitApplication else { return false }
        return e.attributeDescriptor(forKeyword: kAEQuitReason) != nil
    }

    private func received(_ m: MenuMessage) {
        switch m {
        case .mirror(let state):
            unsaved = state.unsaved
            model.mirror(state.keepingClicks(sent: sent, local: model.switchTarget))
            // The item once there is something to show.
            if item == nil {
                item = StatusItemController(model: model) { [weak self] in self?.forward($0) }
                link?.send(.ready)
            }
        case .closeMenu:
            item?.close()
        case .ping(let n):
            // From the main thread: an agent that hangs does not answer.
            link?.send(.pong(n))
        case .ready, .action, .pong, .quitting:
            break
        }
    }

    private func forward(_ a: MenuAction) {
        if let app, a.bringsAppForward(unsaved: unsaved, active: model.library.activeID) {
            NSApp.activate()
            NSApp.yieldActivation(to: app)
        }
        sent += 1
        link?.send(.action(a))
    }
}

let delegate = MainActor.assumeIsolated { Agent() }
let application = NSApplication.shared
application.delegate = delegate
// LSUIElement says so too; set here as well, before anything shows.
application.setActivationPolicy(.accessory)
application.run()
