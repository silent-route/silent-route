import Darwin
import Foundation
import OSLog
import VPNCore
import VPNIPC

// The menu bar item lives in a process of its own, "Silent Route Menu"
// (Contents/Helpers), an agent app (LSUIElement) with no Dock icon. macOS
// lets only such an app's menus into another app's full-screen space — the
// system's own menu bar items belong to agents too (Control Center,
// SystemUIServer). The app keeps its Dock icon and stays the one place
// where things happen: the agent shows the app's state as the app sends it
// (`MenuMirror`) and hands every click back to it (`MenuAction`).
//
// The two talk over a socket pair the app makes before starting the agent,
// one end as the agent's standard input: nobody else holds an end, so
// nothing else can speak on it, and each sees the other go when the socket
// closes.

/// What the agent's menu shows: the app's state.
public struct MenuMirror: Codable, Equatable, Sendable {
    public enum Helper: Codable, Equatable, Sendable {
        case unknown, notInstalled, broken(String), ready
    }

    public struct Update: Codable, Equatable, Sendable {
        /// A newer version to install from the menu.
        public var available: String?
        /// The step under way while one installs.
        public var installing: String?
        public init(available: String? = nil, installing: String? = nil) {
            self.available = available
            self.installing = installing
        }
    }

    public var helper: Helper
    public var helperVersion: String?
    public var status: VPNStatus
    public var activeProfile: IPC.ProfileRef?
    public var otherUsersVPN: Bool
    /// nil: as last sent — it goes only when it changes, not with each
    /// second's speed.
    public var library: ProfileLibrary?
    public var speed: Speed?
    public var sessionBytes: Speed?
    public var uptimeSince: Date?
    public var switchTarget: Bool?
    public var busy: Bool
    public var notice: AppModel.Notice?
    public var update: Update
    /// Profiles with unsaved changes in the app's window: connecting to
    /// one, or switching to it, asks about them there first.
    public var unsaved: [UUID]
    /// How many of this agent's clicks the app had taken when it sent this
    /// (`MenuAgentHost`): a state sent before the last click does not undo
    /// what the click already shows (`keepingClicks`).
    public var actionsHandled = 0

    /// What the agent shows of this state: while the app has not yet taken
    /// all its clicks (`sent`), the switch stays where the last click put
    /// it (`local`) rather than going back for a moment.
    public func keepingClicks(sent: Int, local: Bool?) -> MenuMirror {
        guard actionsHandled < sent else { return self }
        var m = self
        m.switchTarget = local
        return m
    }
}

/// A click in the agent's menu, done by the app.
public enum MenuAction: Codable, Equatable, Sendable {
    case setOn(Bool)
    case activate(UUID)
    case installHelper
    case openMain
    case emergencyRestore
    case quit
    case installUpdate
    case captiveLogin
}

extension MenuAction {
    /// The app shows a window or an alert for it, and so must come to the
    /// front: the agent, which the click made active, hands the focus on
    /// (only the active app can — cooperative activation, macOS 14). The
    /// rest leave the focus where it was, as a menu bar item's clicks do.
    /// - Parameters:
    ///   - unsaved: profiles with unsaved changes in the app's window.
    ///   - active: the active profile.
    public func bringsAppForward(unsaved: [UUID], active: UUID?) -> Bool {
        switch self {
        case .openMain, .emergencyRestore, .quit, .installUpdate, .captiveLogin: true
        // macOS's own password prompt comes up in front by itself.
        case .installHelper: false
        case .setOn(let on): on && active.map(unsaved.contains) == true
        case .activate(let id): unsaved.contains(id)
        }
    }
}

/// One message on the link, either way.
public enum MenuMessage: Codable, Equatable, Sendable {
    /// App → agent: the state to show.
    case mirror(MenuMirror)
    /// App → agent: a window or an alert takes over; close the menu.
    case closeMenu
    /// Agent → app: the item is in the menu bar.
    case ready
    /// Agent → app: a click to carry out.
    case action(MenuAction)
    /// App → agent, every few seconds: are you there? The agent answers
    /// from its main thread, so an agent that hangs is found out.
    case ping(Int)
    /// Agent → app: the answer.
    case pong(Int)
    /// Agent → app: it was asked to quit — by logout, restart or shutdown
    /// (`system`), or from Activity Monitor — rather than ending by fault.
    case quitting(system: Bool)
}

/// Messages over a connected stream socket, each a 4-byte big-endian
/// length and that many bytes of JSON. Reads on a queue of its own, handed
/// to the main actor; writes in order on the same queue. `closed` comes
/// once, when the other end goes (or sends something unreadable), and the
/// socket is closed then.
public final class MenuLink: @unchecked Sendable {
    /// Larger than any library: anything over it is not ours.
    static let maxMessage = 32 << 20

    private let fd: Int32
    private let queue = DispatchQueue(label: "org.silentroute.menu-link")
    private var source: DispatchSourceRead?
    private var buffer = Data()
    private var isClosed = false
    private let received: @MainActor (MenuMessage) -> Void
    private let closed: @MainActor () -> Void

    static let log = Logger(subsystem: "org.silentroute.app", category: "menu-link")

    /// Takes over `fd`: the link closes it.
    public init(fd: Int32, received: @escaping @MainActor (MenuMessage) -> Void,
                closed: @escaping @MainActor () -> Void) {
        self.fd = fd
        self.received = received
        self.closed = closed
        var on: Int32 = 1
        // A write to a socket whose reader is gone fails instead of killing
        // the process.
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // A reader that stops reading (hung) breaks the link rather than
        // stopping the writer for good.
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.readAvailable() }
        s.setCancelHandler { [fd] in Darwin.close(fd) }
        source = s
        s.resume()
    }

    deinit { source?.cancel() }

    /// `written` comes on the main actor once the message is out (or could
    /// not be sent).
    public func send(_ message: MenuMessage, written: (@MainActor @Sendable () -> Void)? = nil) {
        guard let body = try? JSONEncoder().encode(message) else { return }
        queue.async { [self] in
            defer { if let written { DispatchQueue.main.async { MainActor.assumeIsolated { written() } } } }
            guard !isClosed else { return }
            var length = UInt32(body.count).bigEndian
            var frame = Data(bytes: &length, count: 4)
            frame.append(body)
            let ok = frame.withUnsafeBytes { raw -> Bool in
                var done = 0
                while done < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + done, raw.count - done)
                    if n > 0 { done += n } else if n < 0, errno == EINTR { continue } else { return false }
                }
                return true
            }
            if !ok {
                Self.log.error("link write failed: \(String(cString: strerror(errno)), privacy: .public)")
                shut()
            }
        }
    }

    /// Closes the link from this end; `closed` still comes.
    public func close() { queue.async { [self] in shut() } }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n < 0, errno == EINTR || errno == EAGAIN { return }
        guard n > 0 else { return shut() }
        chunk.withUnsafeBytes { buffer.append($0.baseAddress!.assumingMemoryBound(to: UInt8.self), count: n) }
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= Self.maxMessage else {
                Self.log.error("link: a message of \(length) bytes")
                return shut()
            }
            guard buffer.count >= 4 + length else { break }
            let body = buffer.subdata(in: buffer.startIndex + 4 ..< buffer.startIndex + 4 + length)
            buffer.removeSubrange(buffer.startIndex ..< buffer.startIndex + 4 + length)
            guard let m = try? JSONDecoder().decode(MenuMessage.self, from: body) else {
                Self.log.error("link: an unreadable message")
                return shut()
            }
            let received = received
            DispatchQueue.main.async { MainActor.assumeIsolated { received(m) } }
        }
    }

    private func shut() {
        guard !isClosed else { return }
        isClosed = true
        source?.cancel()
        let closed = closed
        DispatchQueue.main.async { MainActor.assumeIsolated { closed() } }
    }

    /// A connected pair: one end for each side.
    public static func socketPair() -> (Int32, Int32)? {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return nil }
        return (fds[0], fds[1])
    }
}
