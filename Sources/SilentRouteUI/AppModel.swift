import AppKit
import Foundation
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import VPNCore
import VPNIPC
import VPNRuntime

/// How the app reaches the helper. The real one is XPC; the snapshot tool
/// and previews use a fake.
public protocol HelperBackend: Sendable {
    func send(_ request: IPC.Request) async throws -> IPC.Response
    /// The helper's files are on disk (it may still not be running).
    var isInstalled: Bool { get }
    /// The build of the installed helper, read from its files.
    var installedVersion: String? { get }
}

extension HelperBackend {
    public var installedVersion: String? { nil }
    /// Live speed measured by the backend itself; nil: read from sing-box's
    /// clash API (the real helper).
    public func speeds() -> AsyncStream<Speed>? { nil }
    /// Whether the helper can be installed, updated or removed from here.
    public var installs: Bool { true }
}

public struct XPCBackend: HelperBackend {
    let client = HelperClient()
    public init() {}
    public func send(_ request: IPC.Request) async throws -> IPC.Response {
        // Downloads (Update Now, a profile's new lists before it is saved)
        // take as long as the network does; the helper gives up after two
        // minutes. A server check takes up to half a minute, and may wait
        // for one before it (another app's, the command line's).
        let timeout: TimeInterval = switch request {
        case .updateRuleLists, .saveProfile: 150
        case .probe: 90
        default: 30
        }
        return try await client.send(request, timeout: timeout)
    }
    public var isInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Library/Application Support/Silent Route/bin/SilentRouteHelper")
    }
    public var installedVersion: String? {
        (try? String(contentsOfFile: "/Library/Application Support/Silent Route/bin/VERSION", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Live speed, bytes per second.
public struct Speed: Codable, Equatable, Sendable {
    public var down: Int64
    public var up: Int64
    public init(down: Int64, up: Int64) { self.down = down; self.up = up }
}

/// Everything the menu bar and the window show, and every action they take.
@MainActor @Observable
public final class AppModel {
    public enum HelperState: Equatable {
        case unknown
        case notInstalled
        /// Installed but not answering, or a different version.
        case broken(String)
        case ready
    }

    public private(set) var helper: HelperState = .unknown
    public private(set) var status = VPNStatus(phase: .off)
    public private(set) var activeProfile: IPC.ProfileRef?
    /// The VPN is on, turned on by another user of this Mac: we see only
    /// that, may turn it off, and change nothing of what it runs.
    public private(set) var otherUsersVPN = false
    /// This user's sessions log every connection (kept by the helper).
    public private(set) var detailedLogs = false
    /// How many of this user's sessions are kept (by the helper).
    public private(set) var keptSessions = SessionLogFormat.defaultKept
    /// The file this user's running session is written to, as the helper
    /// says; nil when none is (or the helper does not answer).
    public private(set) var sessionLog: String?
    public private(set) var library = ProfileLibrary()
    /// Profiles being edited, as they are now: kept until saved or
    /// discarded, while the user looks at other pages (see Drafts.swift).
    public internal(set) var drafts: [Profile.ID: Profile] = [:]
    /// Why a profile's last save failed, until the next try.
    public internal(set) var saveErrors: [Profile.ID: String] = [:]
    /// The profile the main window shows, which the menu bar's Save and
    /// Revert act on.
    public var shownProfile: Profile.ID?
    /// Asks what to do with unsaved changes; the app's alert, or a stand-in
    /// in tests.
    public var askAboutUnsaved: @MainActor ([Profile], UnsavedReason) -> UnsavedChoice = UnsavedAlert.ask
    /// Server checks, shared by every list of servers.
    public let serverChecks = ServerChecks()
    public private(set) var speed: Speed?
    /// Bytes since the uptime's start (`uptimeSince`). sing-box counts from
    /// its own start, so when counting the whole session, what earlier
    /// sing-box runs carried is added on (`sessionCarry`).
    public private(set) var sessionBytes: Speed?
    private var sessionCarry = Speed(down: 0, up: 0)
    private var sessionKey: Date?
    /// Speed since `uptimeSince`, for Monitor's chart (see SpeedHistory).
    public internal(set) var history = SpeedHistory()
    /// The start `history` counts from; a new one starts it afresh.
    private var historySession: Date?

    /// Where the uptime counts from, as chosen in Settings: this connection,
    /// or the whole session since the VPN was turned on.
    public var uptimeSince: Date? {
        if forward != nil { return mirroredUptime }
        return Preferences.sessionCounter == .session ? (status.sessionSince ?? status.connectedSince) : status.connectedSince
    }
    /// The installed helper's build, from its last answer.
    public private(set) var helperVersion: String?

    /// The helper came from another build of the app: offer to update it.
    public var helperOutdated: Bool {
        if helper == .broken(Self.otherVersion) { return true }
        guard helper == .ready, let h = helperVersion, let mine = Self.appVersion else { return false }
        return h != mine
    }

    static let otherVersion = "The installed helper is from another version of Silent Route. Update it to continue — your profiles are kept."

    static var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
    /// A command is in flight (toggle, switch, save…): controls disable.
    public var busy: Bool { inFlight > 0 }
    /// Commands in flight: turning off while turning on is two at once.
    private var inFlight = 0
    /// The outcome of the last user action: what went wrong, until the next
    /// action or until closed; what went right, for a few seconds.
    public var notice: Notice? {
        didSet {
            guard let n = notice, !n.isError, n != oldValue else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.noticeSeconds))
                if self?.notice?.id == n.id { self?.notice = nil }
            }
        }
    }
    static var noticeSeconds: Double = 6

    public struct Notice: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var text: String
        public var isError: Bool
        public init(_ text: String, isError: Bool) { self.text = text; self.isError = isError }
    }

    let backend: HelperBackend
    private var libraryRevision: Int?
    private var polling: Task<Void, Never>?
    private var traffic: Task<Void, Never>?

    public init(backend: HelperBackend) {
        self.backend = backend
    }

    /// For the snapshot tool: a model frozen in a given state.
    public init(preview backend: HelperBackend, helper: HelperState, status: VPNStatus, library: ProfileLibrary,
                speed: Speed? = nil, session: Speed? = nil, notice: Notice? = nil,
                history: SpeedHistory = SpeedHistory()) {
        self.history = history
        self.backend = backend
        self.helper = helper
        self.status = status
        self.library = library
        self.activeProfile = library.active.map { IPC.ProfileRef(id: $0.id, name: $0.name) }
        self.speed = speed
        self.sessionBytes = session
        self.notice = notice
    }

    // MARK: - Polling

    public func startPolling() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                // Quicker while something is changing.
                let fast = [.connecting, .reconnecting, .stopping].contains(self.status.phase) || self.busy
                try? await Task.sleep(for: .milliseconds(fast ? 400 : 1500))
            }
        }
    }

    public func refresh() async {
        do {
            apply(try await backend.send(.status))
            if helper != .ready { helper = .ready }
        } catch {
            if backend.isInstalled, let v = backend.installedVersion, let mine = Self.appVersion, v != mine {
                // A helper from another build (this app was just updated, or
                // came from another download): it does not accept this
                // app's signature. Updating it is the way forward.
                helper = .broken(Self.otherVersion)
                // Still show whether that helper's VPN is on, so it can be
                // turned off from here.
                if backend.isInstalled, FileManager.default.isExecutableFile(atPath: Self.installedCLI) {
                    let (phase, ks) = Self.legacyPhase(await Self.runInstalledCLI(["status"]))
                    status = VPNStatus(phase: phase, killSwitchOn: ks)
                    stopTraffic()
                    return
                }
            } else {
                helper = backend.isInstalled ? .broken(error.localizedDescription) : .notInstalled
            }
            status = VPNStatus(phase: .off)
            stopTraffic()
        }
    }

    private func apply(_ r: IPC.Response) {
        if let s = r.status {
            RouteNotifier.shared.update(from: status, to: s, profile: library.active)
            status = s
        }
        if let v = r.helperVersion { helperVersion = v }
        otherUsersVPN = r.otherUsersVPN ?? false
        if let d = r.detailedLogs { detailedLogs = d }
        if let k = r.keptSessions { keptSessions = k }
        if r.status != nil { sessionLog = r.sessionLog }
        activeProfile = r.activeProfile
        if let lib = r.library {
            library = lib
            libraryRevision = r.libraryRevision
            pruneDrafts()
        } else if let rev = r.libraryRevision, rev != libraryRevision {
            Task { await self.reloadLibrary() }
        }
        if status.phase == .connected { startTraffic() } else { stopTraffic() }
    }

    func reloadLibrary() async {
        if let r = try? await backend.send(.getLibrary) { apply(r) }
    }

    // MARK: - Commands

    /// Runs a helper command with the busy flag and error reporting.
    @discardableResult
    func run(_ request: IPC.Request, success: String? = nil) async -> Bool {
        inFlight += 1
        defer { inFlight -= 1 }
        // A new action: the last one's outcome no longer applies.
        notice = nil
        do {
            apply(try await backend.send(request))
            if let success { notice = Notice(success, isError: false) }
            return true
        } catch {
            notice = Notice(error.localizedDescription, isError: true)
            await refresh()
            return false
        }
    }

    public var isOn: Bool { [.connecting, .connected, .reconnecting].contains(status.phase) }

    /// Where a click on the switch sent it, until the helper has done it
    /// (starting can take a while): the switch moves at once and the state
    /// catches up.
    public internal(set) var switchTarget: Bool?

    /// The switch's position: where it was sent, else the state.
    public var switchShowsOn: Bool { switchTarget ?? isOn }

    /// On and in colour only once the tunnel is up and its servers checked;
    /// on but grey while it comes up or reconnects.
    public var switchIsLit: Bool {
        switchShowsOn && switchTarget == nil && status.phase == .connected && !status.checkingServers
    }

    /// The state as shown: "connecting" from the click on, before the
    /// helper has said so.
    public var shownStatus: VPNStatus {
        guard switchTarget == true, status.phase == .off else { return status }
        var s = status
        s.phase = .connecting
        s.lastError = nil
        return s
    }

    /// The switch takes a click: nothing else is in flight or settling —
    /// except a start, which a click cancels, as the system's own VPN
    /// switch does.
    public var switchTakesClicks: Bool {
        guard switchEnabled, status.phase != .stopping else { return false }
        return switchTarget == true || (switchTarget == nil && !busy)
    }

    /// A start sent and not answered yet.
    private var starting = false

    /// The switch can be used: on needs a helper of this version and a
    /// profile; off works with any helper (see `legacy`).
    public var switchEnabled: Bool {
        if helper == .ready { return library.active != nil }
        return helperOutdated && isOn
    }

    /// Off and Emergency Restore work with any installed helper.
    public var canTurnOff: Bool { helper == .ready || helperOutdated }

    /// A click from the menu bar agent: the switch moves before the next
    /// state goes back to it (so it never shows the old position again),
    /// the rest as `setOn`.
    public func setOnFromMenu(_ on: Bool) {
        switchTarget = on
        Task { await setOn(on) }
    }

    public func setOn(_ on: Bool) async {
        if let forward {
            // The app does it; the switch moves now, as there.
            switchTarget = on
            forward(.setOn(on))
            return
        }
        switchTarget = on
        // A later click owns the switch from then on.
        defer { if switchTarget == on { switchTarget = nil } }
        if on, helper == .ready, let id = library.activeID {
            guard await resolveUnsaved([id], .connect) else { return }
        }
        notice = nil
        if helper != .ready, helperOutdated {
            guard !on else {
                notice = Notice("Update the helper first (macOS asks for an administrator password).", isError: true)
                return
            }
            await legacy(["down"])
            return
        }
        if on {
            starting = true
            defer { starting = false }
            await run(.start)
        } else {
            await startReachedHelper()
            await run(.stop)
        }
    }

    /// Each request travels on a connection of its own, so a stop sent
    /// right behind a start (a quick second click) could reach the helper
    /// first and leave the VPN on. A stop that cancels a start goes once
    /// the helper says it is connecting, or the start is over.
    private func startReachedHelper() async {
        while starting && status.phase == .off {
            await refresh()
            guard starting && status.phase == .off else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The installed helper's own command line: the same build and the same
    /// signature as the helper, so it is let in even when this app — from
    /// another version, signed differently — is not. Used to turn the VPN
    /// off, restore the network and read the state in that case; never to
    /// change anything else.
    nonisolated static let installedCLI = "/Library/Application Support/Silent Route/bin/sroute"

    @discardableResult
    func legacy(_ args: [String]) async -> String {
        inFlight += 1
        defer { inFlight -= 1 }
        let out = await Self.runInstalledCLI(args)
        await refresh()
        return out
    }

    /// The exit status only: 0 when the helper answered and did it.
    nonisolated static func runInstalledCLIStatus(_ args: [String]) async -> Int32 {
        #if SR_DEMO
        return -1   // the UI demo never drives the real helper
        #else
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: installedCLI)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return -1 }
            p.waitUntilExit()
            return p.terminationStatus
        }.value
        #endif
    }

    nonisolated static func runInstalledCLI(_ args: [String]) async -> String {
        #if SR_DEMO
        return ""   // the UI demo never drives the real helper
        #else
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: installedCLI)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            guard (try? p.run()) != nil else { return "" }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }.value
        #endif
    }

    /// The state as an older helper's command line prints it.
    nonisolated static func legacyPhase(_ text: String) -> (VPNPhase, killSwitch: Bool) {
        let first = text.split(separator: "\n").first.map(String.init) ?? ""
        let phase: VPNPhase
        if first.hasPrefix("●") { phase = .connected }
        else if first.contains("Reconnecting") { phase = .reconnecting }
        else if first.contains("Connecting") { phase = .connecting }
        else if first.contains("Disconnecting") { phase = .stopping }
        else { phase = .off }
        return (phase, text.contains("kill switch: on"))
    }

    /// From the next session on (the next log file).
    public func setDetailedLogs(_ on: Bool) async {
        detailedLogs = on
        await run(.setDetailedLogs(on))
    }

    /// Older sessions are deleted at once.
    public func setKeptSessions(_ n: Int) async {
        keptSessions = n
        await run(.setKeptSessions(n))
    }

    public func activate(_ id: Profile.ID) async {
        guard id != library.activeID else { return }
        if let forward { return forward(.activate(id)) }
        // The VPN runs a profile as saved: its unsaved changes first.
        guard await resolveUnsaved([id], .activate) else { return }
        notice = nil
        await run(.activateProfile(id))
    }

    public func panic() async {
        if helper != .ready, helperOutdated {
            await legacy(["panic"])
            notice = Notice("Network restored: the VPN is off and nothing is blocked", isError: false)
            return
        }
        await run(.panic, success: "Network restored: the VPN is off and nothing is blocked")
    }

    /// Saves and returns nil, or returns why not.
    public func save(_ p: Profile) async -> String? {
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            apply(try await backend.send(.saveProfile(p)))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Changes the server library at once and saves it.
    public func setServers(_ servers: [Tunnel]) {
        library.servers = servers
        Task { await saveServers(servers) }
    }

    /// A copy of a profile's server in the library.
    public func addToLibrary(_ t: Tunnel) {
        setServers(library.servers + [ServerCopy.copy(t, among: library.servers)])
    }

    /// Replaces the server library; nil, or why it was not saved (the
    /// library is then as the helper has it).
    @discardableResult
    public func saveServers(_ servers: [Tunnel]) async -> String? {
        library.servers = servers
        do {
            apply(try await backend.send(.saveServers(servers)))
            return nil
        } catch {
            if let r = try? await backend.send(.getLibrary) { apply(r) }
            notice = .init(error.localizedDescription, isError: true)
            return error.localizedDescription
        }
    }

    /// The VPN runs this profile: it cannot be deleted now (the helper
    /// refuses too).
    public func inUse(_ id: Profile.ID) -> Bool {
        id == library.activeID && status.phase != .off && !otherUsersVPN
    }

    public func delete(_ id: Profile.ID) async {
        await run(.deleteProfile(id))
    }

    static let defaultProfileName = "New Profile"

    /// "New Profile", "New Profile 3": a name nobody chose.
    static func isDefaultName(_ name: String) -> Bool {
        name.range(of: #"^New Profile( \d+)?$"#, options: .regularExpression) != nil
    }

    public func newProfile() async -> Profile.ID? {
        let p = Profile.blank(name: library.freeName(Self.defaultProfileName))
        return await save(p) == nil ? p.id : nil
    }

    public func duplicate(_ p: Profile) async -> Profile.ID? {
        var copy = library.prepareImport(p)
        copy.name = library.freeName(p.name + " Copy")
        return await save(copy) == nil ? copy.id : nil
    }

    // MARK: - The menu bar agent

    /// Set in the menu bar agent (see MenuLink.swift): its model shows the
    /// app's state (`mirror(_:)`) and hands each action to the app, which
    /// does it as it does its own — the agent never talks to the helper.
    public var forward: (@MainActor (MenuAction) -> Void)?
    /// What the app's updater offers, in the agent, which has none.
    public private(set) var mirroredUpdate = MenuMirror.Update()
    private var mirroredUptime: Date?

    /// The state the agent's menu shows.
    public var menuMirror: MenuMirror {
        let h: MenuMirror.Helper = switch helper {
        case .unknown: .unknown
        case .notInstalled: .notInstalled
        case .broken(let why): .broken(why)
        case .ready: .ready
        }
        return MenuMirror(helper: h, helperVersion: helperVersion, status: status, activeProfile: activeProfile,
                          otherUsersVPN: otherUsersVPN, library: library, speed: speed, sessionBytes: sessionBytes,
                          uptimeSince: uptimeSince, switchTarget: switchTarget, busy: busy, notice: notice,
                          update: menuUpdate, unsaved: unsavedProfiles.map(\.id))
    }

    /// Takes the app's state, in the agent. Only what changed is set, so
    /// views that show the rest are left alone.
    public func mirror(_ m: MenuMirror) {
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<AppModel, T>, _ value: T) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        let h: HelperState = switch m.helper {
        case .unknown: .unknown
        case .notInstalled: .notInstalled
        case .broken(let why): .broken(why)
        case .ready: .ready
        }
        set(\.helper, h)
        set(\.helperVersion, m.helperVersion)
        set(\.status, m.status)
        set(\.activeProfile, m.activeProfile)
        set(\.otherUsersVPN, m.otherUsersVPN)
        if let library = m.library { set(\.library, library) }
        set(\.speed, m.speed)
        set(\.sessionBytes, m.sessionBytes)
        set(\.mirroredUptime, m.uptimeSince)
        set(\.switchTarget, m.switchTarget)
        set(\.inFlight, m.busy ? 1 : 0)
        set(\.notice, m.notice)
        set(\.mirroredUpdate, m.update)
    }

    // MARK: - Traffic

    private func startTraffic() {
        guard traffic == nil else { return }
        traffic = Task { [weak self] in
            guard let self else { return }
            if let own = self.backend.speeds() {
                if self.uptimeSince != self.historySession {
                    self.history = SpeedHistory()
                    self.historySession = self.uptimeSince
                }
                self.sessionBytes = self.sessionBytes ?? Speed(down: 0, up: 0)
                for await s in own { self.received(s) }
                if !Task.isCancelled { self.traffic = nil }
                return
            }
            guard let r = try? await self.backend.send(.apiCredentials), let api = r.api else {
                // Asked again on the next refresh, not left without speed
                // for the rest of the connection.
                if !Task.isCancelled { self.traffic = nil }
                return
            }
            // The same count as the uptime: a new one, or a new sing-box run
            // of the same session.
            if self.uptimeSince != self.sessionKey {
                self.sessionKey = self.uptimeSince
                self.sessionCarry = Speed(down: 0, up: 0)
            } else if let s = self.sessionBytes {
                self.sessionCarry = s
            }
            // The totals so far once, then each second's bytes added on.
            var total = self.sessionCarry
            if let d = try? await TrafficMonitor.request(api, "GET", "/connections"),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                total.down += (obj["downloadTotal"] as? NSNumber)?.int64Value ?? 0
                total.up += (obj["uploadTotal"] as? NSNumber)?.int64Value ?? 0
            }
            self.sessionBytes = total
            // The chart's history counts from where the uptime does: this
            // connection, or the whole session across reconnects.
            if self.uptimeSince != self.historySession {
                self.history = SpeedHistory()
                self.historySession = self.uptimeSince
            }
            await TrafficStream.run(port: api.port, secret: api.secret) { [weak self] s in
                await MainActor.run { self?.received(s) }
            }
            // Stopped from outside, `traffic` may be a newer stream's already.
            if !Task.isCancelled { self.traffic = nil }
        }
    }

    /// A second's speed: shown, charted, and added to the session's bytes.
    private func received(_ s: Speed?) {
        speed = s
        if let s { history.add(s, at: Date()) } else { history.pause(at: Date()) }
        if let s, var t = sessionBytes {
            t.down += s.down
            t.up += s.up
            sessionBytes = t
        }
    }

    private func stopTraffic() {
        if traffic != nil { history.pause(at: Date()) }
        traffic?.cancel()
        traffic = nil
        speed = nil
        if status.phase == .off {
            sessionBytes = nil
            sessionCarry = Speed(down: 0, up: 0)
            sessionKey = nil
        }
    }

    // MARK: - Helper installation

    public enum PrivilegedResult: Equatable, Sendable {
        case done
        case cancelled
        case failed(String)
    }

    /// Runs the bundled installer as root through the standard administrator
    /// password prompt — macOS's own dialog; the app never sees the password.
    func runInstaller(_ args: [String]) async -> PrivilegedResult {
        guard backend.installs else { return .failed("There is no helper to install in this build") }
        guard let script = Bundle.main.url(forResource: "install-helper", withExtension: "sh") else {
            return .failed("The installer is missing from the app bundle — rebuild the app")
        }
        return await Self.runInstaller(script, args)
    }

    /// One installer at a time: NSAppleScript is not safe to run twice at
    /// once, and two installers (an update and Update Helper) must not race.
    nonisolated private static let installerLock = NSLock()

    /// `script` with `args`, as root, after macOS's password prompt.
    nonisolated static func runInstaller(_ script: URL, _ args: [String]) async -> PrivilegedResult {
        await Task.detached { installerLock.withLock { runInstallerNow(script, args) } }.value
    }

    nonisolated private static func runInstallerNow(_ script: URL, _ args: [String]) -> PrivilegedResult {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = ([script.path] + args).map(q).joined(separator: " ")
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return .done }
        // -128: the user cancelled the password prompt.
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { return .cancelled }
        return .failed(error[NSAppleScript.errorMessage] as? String ?? "\(error)")
    }

    /// Install and update are the same operation; profiles are kept.
    public func installHelper() async {
        if let forward { return forward(.installHelper) }
        let updating = helper == .ready
        inFlight += 1
        defer { inFlight -= 1 }
        // Who installs: an earlier version's shared profiles become theirs.
        switch await runInstaller(["install", "--user", NSUserName()]) {
        case .done: notice = Notice(updating ? "Helper updated" : "Helper installed", isError: false)
        case .cancelled: break
        case .failed(let m):
            notice = Notice("Installation failed: \(m)", isError: true)
            if updating { await Updater.shared.reportHelperFailure(m) }
        }
        await refresh()
        await reloadLibrary()
    }

    /// Removes everything, then moves the app to the Trash and quits.
    /// - Parameter keepProfiles: each user's profiles are copied to their home first.
    public func uninstallEverything(keepProfiles: Bool, keepLogs: Bool = false) async {
        inFlight += 1
        defer { inFlight -= 1 }
        var args = ["uninstall", "--yes", "--user", NSUserName()]
        if keepProfiles { args.append("--keep-profiles") }
        if keepLogs { args.append("--keep-logs") }
        switch await runInstaller(args) {
        case .cancelled:
            return
        case .failed(let m):
            notice = Notice("Uninstall did not finish: \(m)", isError: true)
            return
        case .done:
            try? await SMAppService.mainApp.unregister()
            _ = try? await NSWorkspace.shared.recycle([Bundle.main.bundleURL])
            NSApp.terminate(nil)
        }
    }

    // MARK: - Import

    /// A .srprofile (or its JSON) chosen, dropped, pasted or opened from
    /// Finder. Only whole profiles: links are added in the Add Exit sheet.
    public func importFile(_ url: URL) async -> Profile.ID? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            notice = Notice("Could not read \(url.lastPathComponent)", isError: true)
            return nil
        }
        guard let p = try? JSONDecoder().decode(Profile.self, from: data) else {
            notice = Notice("\(url.lastPathComponent) is not a Silent Route profile", isError: true)
            return nil
        }
        return await importProfile(p)
    }

    /// A profile's JSON pasted as text.
    public func importProfileText(_ text: String) async -> Profile.ID? {
        guard let p = try? JSONDecoder().decode(Profile.self, from: Data(text.utf8)) else {
            notice = Notice("The clipboard holds no Silent Route profile. To add a tunnel or proxy by its link, use Add Exit in a profile.",
                            isError: true)
            return nil
        }
        return await importProfile(p)
    }

    func importProfile(_ p: Profile) async -> Profile.ID? {
        let new = library.prepareImport(p)
        if let err = await save(new) {
            notice = Notice("Profile not imported: \(err)", isError: true)
            return nil
        }
        notice = Notice("Imported the profile “\(new.name)”", isError: false)
        return new.id
    }

    /// A server check made by the helper: the way the VPN reaches the
    /// server, directly, even while the VPN is on.
    public func probe(_ t: Tunnel) async throws -> Probe.Report {
        let r = try await backend.send(.probe(t))
        if let e = r.error { throw AppModelError(message: e) }
        guard let report = r.probe else { throw AppModelError(message: "the helper did not answer the check") }
        return report
    }

    /// The state of lists, by address; with `update`, after downloading
    /// them now.
    public func ruleLists(_ urls: [String], update: Bool = false) async throws -> [RuleListInfo] {
        let r = try await backend.send(update ? .updateRuleLists(urls) : .ruleLists(urls))
        if let e = r.error { throw AppModelError(message: e) }
        return r.ruleLists ?? []
    }

    /// The network wants a login, and this user owns the VPN.
    public var captivePending: Bool { status.captivePortal && !otherUsersVPN }

    /// The login-page proxy, while a Wi-Fi login is pending.
    public func captiveProxy() async -> SingBoxConfig.LocalProxy? {
        try? await backend.send(.captiveLogin).captiveProxy
    }

    /// For the Monitor page; nil while not connected.
    public func apiCredentials() async -> IPC.APICredentials? {
        try? await backend.send(.apiCredentials).api
    }
}

/// The clash API's /traffic endpoint: one JSON line a second,
/// {"up": bytes/s, "down": bytes/s}.
enum TrafficStream {
    static func run(port: Int, secret: String, update: @escaping @Sendable (Speed?) async -> Void) async {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/traffic")!)
        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 3600
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        guard let (bytes, _) = try? await session.bytes(for: req) else { return }
        do {
            for try await line in bytes.lines {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                let up = (obj["up"] as? NSNumber)?.int64Value ?? 0
                let down = (obj["down"] as? NSNumber)?.int64Value ?? 0
                await update(Speed(down: down, up: up))
            }
        } catch {}
        await update(nil)
    }
}

extension UTType {
    /// A Silent Route profile file (.srprofile): the profile as JSON.
    public static let silentRouteProfile = UTType(exportedAs: "org.silentroute.app.profile", conformingTo: .json)
}

struct AppModelError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
