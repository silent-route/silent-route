import CryptoKit
import Foundation
import VPNCore
import VPNRuntime

/// The real sing-box: a root-owned, hash-checked binary, started through the
/// helper's own trampoline so it runs with the Silent Route group (pf's kill
/// switch lets only that group out).
///
/// With Xray next to it for the servers it carries (`XrayConfig`): checked
/// and started the same way, before sing-box, and paired with it — when
/// either ends, the other is stopped, and the controller sees sing-box end.
public final class SingBoxEngine: Engine, @unchecked Sendable {
    let paths: Paths
    let group: UInt32
    /// The helper executable; `helper exec-engine <gid> <binary> <args…>`
    /// drops to the group and execs sing-box (see SilentRouteHelper/main.swift).
    let trampoline: String
    let expectedSHA256: String?
    let expectedXraySHA256: String?

    private let lock = NSLock()
    private var processes: [Int32: Process] = [:]
    /// Each sing-box's Xray, by sing-box's pid.
    private var sidecars: [Int32: Process] = [:]
    private var api: (port: Int, secret: String)?
    /// Where sing-box's output goes: the session log's file. Without one
    /// (it should not happen) the shared sing-box.log.
    private let output: @Sendable () -> FileHandle?

    public init(paths: Paths, group: UInt32, trampoline: String,
                expectedSHA256: String? = VPNCore.singBoxSHA256[SingBoxEngine.machineArch],
                expectedXraySHA256: String? = VPNCore.xraySHA256[SingBoxEngine.machineArch],
                output: @escaping @Sendable () -> FileHandle? = { nil }) {
        self.output = output
        self.paths = paths
        self.group = group
        self.trampoline = trampoline
        self.expectedSHA256 = expectedSHA256
        self.expectedXraySHA256 = expectedXraySHA256
    }

    public static var machineArch: String {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }

    struct Refused: Error, LocalizedError {
        var errorDescription: String?
    }

    /// Before every use: the binary must be exactly the pinned build, and
    /// owned by root so nobody can swap it between this check and exec.
    /// The pinned sing-box, checked: for one-off runs (a server check).
    public func verifiedBinary() throws -> String {
        try verifyBinary()
        return paths.singBox.path
    }

    /// The pinned Xray, checked the same way.
    public func verifiedXray() throws -> String {
        try verify(paths.xray, "Xray", expectedXraySHA256)
        return paths.xray.path
    }

    func verifyBinary() throws { try verify(paths.singBox, "sing-box", expectedSHA256) }

    func verify(_ binary: URL, _ name: String, _ expected: String?) throws {
        // The file and every folder above it: a folder others can write to
        // would let them swap the file between this check and the exec. Ours
        // (the file, bin, the installation) are root's alone; the system's
        // above them must at least be root's and not open to everyone (some
        // Macs let admins write to /Library/Application Support).
        var url = binary
        while true {
            let ours = url.path.hasPrefix(paths.root.path)
            guard Self.rootOwned(url.path, groupMayWrite: !ours) else {
                throw Refused(errorDescription: "\(url.path) is writable by non-root users; refusing to run \(name)")
            }
            if url.path == "/" { break }
            url.deleteLastPathComponent()
        }
        guard let want = expected else { throw Refused(errorDescription: "no pinned \(name) for this CPU") }
        guard let data = try? Data(contentsOf: binary, options: .mappedIfSafe) else {
            throw Refused(errorDescription: "\(name) is not installed; reinstall the helper (Settings › Helper)")
        }
        let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard got == want else {
            throw Refused(errorDescription: "\(name) does not match the pinned checksum; reinstall Silent Route")
        }
    }

    /// Owned by root, not a link, and not writable by others (nor by the
    /// group, unless `groupMayWrite`).
    static func rootOwned(_ path: String, groupMayWrite: Bool) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return false }
        return st.st_uid == 0 && st.st_mode & (groupMayWrite ? 0o002 : 0o022) == 0
    }

    func writeConfig(_ data: Data, to file: URL? = nil) throws {
        let file = file ?? paths.config
        let fm = FileManager.default
        try fm.createDirectory(at: paths.run, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.removeItem(at: file)
        // Created 0600 from the start: the config holds tunnel passwords.
        guard fm.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Refused(errorDescription: "cannot write \(file.path)")
        }
    }

    public func check(config: EngineConfig) async throws {
        try verifyBinary()
        try writeConfig(config.singBox)
        let r = await Command.run(paths.singBox.path, ["check", "-c", paths.config.path, "-D", paths.run.path])
        guard r.ok else { throw Command.Failed(tool: "sing-box check", output: r.text) }
        if let xray = config.xray {
            try verify(paths.xray, "Xray", expectedXraySHA256)
            try writeConfig(xray, to: paths.xrayConfig)
            // Reads the config only: nothing listens, nothing connects.
            let r = await Command.run(paths.xray.path, ["run", "-test", "-c", paths.xrayConfig.path], timeout: 30)
            guard r.ok else { throw Command.Failed(tool: "xray -test", output: r.text) }
        } else {
            try? FileManager.default.removeItem(at: paths.xrayConfig)
        }
    }

    /// `sing-box rule-set <arguments>` (compile, decompile): a downloaded
    /// list is read whole, as sing-box reads it on start. nil: it could;
    /// else its complaint.
    public func ruleSet(_ arguments: [String]) async -> String? {
        do { try verifyBinary() } catch { return error.localizedDescription }
        let r = await Command.run(paths.singBox.path, ["rule-set"] + arguments + ["--disable-color"], timeout: 60)
        guard !r.ok else { return nil }
        let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "exit \(r.status)" : String(text.prefix(200))
    }

    public func launch(config: EngineConfig, onExit: @escaping @Sendable (Int32) -> Void) async throws -> Int32 {
        try verifyBinary()
        try writeConfig(config.singBox)
        let api = Self.clashAPI(in: config.singBox)
        // An Xray an earlier helper left (it crashed, or was killed) holds
        // ports nobody uses any more.
        await stopStrayXray()
        var xray: XrayRun?
        if let x = config.xray { xray = try await launchXray(x) }

        let log: FileHandle
        if let session = output() {
            log = session
        } else {
            try FileManager.default.createDirectory(at: paths.run, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            rotateLog()
            if !FileManager.default.fileExists(atPath: paths.singBoxLog.path) {
                FileManager.default.createFile(atPath: paths.singBoxLog.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            log = try FileHandle(forWritingTo: paths.singBoxLog)
            log.seekToEndOfFile()
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: trampoline)
        p.arguments = ["exec-engine", String(group), paths.singBox.path,
                       "run", "-c", paths.config.path, "-D", paths.run.path, "--disable-color"]
        p.currentDirectoryURL = paths.run
        p.standardOutput = log
        p.standardError = log
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let pid = proc.processIdentifier
            let sidecar = self?.lock.withLock { () -> Process? in
                _ = self?.processes.removeValue(forKey: pid)
                return self?.sidecars.removeValue(forKey: pid)
            }
            try? log.close()
            // Its Xray goes with it.
            if let sidecar { XraySidecar.stop(sidecar) }
            onExit(pid)
        }
        do {
            try p.run()
        } catch {
            if let xray { XraySidecar.stop(xray.process) }
            throw error
        }
        let pid = p.processIdentifier
        lock.withLock {
            processes[pid] = p
            if let xray { sidecars[pid] = xray.process }
            self.api = api
        }
        // An Xray that ends takes sing-box with it: the controller sees the
        // engine end and starts both again (behind the kill switch).
        xray?.pair(pid)
        return pid
    }

    /// An Xray started for a sing-box not started yet: it is told which
    /// one once there is one.
    final class XrayRun: @unchecked Sendable {
        let process: Process
        /// Stops a sing-box, if it is still the one this engine started (its
        /// pid is not handed on).
        let stop: @Sendable (Int32) -> Void
        private let lock = NSLock()
        private var partner: Int32?
        private var ended = false
        init(process: Process, stop: @escaping @Sendable (Int32) -> Void) {
            self.process = process
            self.stop = stop
        }

        /// Its sing-box; stopped right away if Xray has already ended.
        func pair(_ pid: Int32) {
            let gone = lock.withLock { () -> Bool in
                partner = pid
                return ended
            }
            if gone { stop(pid) }
        }

        func exited() {
            let pid = lock.withLock { () -> Int32? in
                ended = true
                return partner
            }
            if let pid { stop(pid) }
        }
    }

    /// SIGTERM to a sing-box of this engine's that is still running.
    private func stopSingBox(_ pid: Int32) {
        let ours = lock.withLock { processes[pid]?.isRunning == true }
        if ours { kill(pid, SIGTERM) }
    }

    /// Xray, with its config written, ready once it listens.
    private func launchXray(_ config: Data) async throws -> XrayRun {
        try verify(paths.xray, "Xray", expectedXraySHA256)
        try writeConfig(config, to: paths.xrayConfig)
        guard let log = output() ?? FileHandle(forWritingAtPath: "/dev/null") else {
            throw Refused(errorDescription: "no log for Xray")
        }
        // Its end may come at any moment, from another thread: told to the
        // run once there is one, and the run checks for an end before that.
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var value: XrayRun?
            var run: XrayRun? {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        let box = Box()
        let process: Process
        do {
            process = try await XraySidecar.start(
                xray: paths.xray.path, config: paths.xrayConfig, launcher: [trampoline, "exec-engine", String(group)],
                directory: paths.run, output: log,
                onExit: { _ in
                    try? log.close()
                    box.run?.exited()
                })
        } catch {
            throw Refused(errorDescription: "\(error.localizedDescription); see the session log")
        }
        let run = XrayRun(process: process) { [weak self] in self?.stopSingBox($0) }
        box.run = run
        if !process.isRunning { run.exited() }
        return run
    }

    /// Xrays at our path that are not this helper's: an earlier helper's,
    /// left running when it crashed or was killed. (A server check's Xray
    /// is this helper's child too.)
    func stopStrayXray() async {
        let me = getpid()
        for pid in Self.processes(at: paths.xray.path) where Self.parent(of: pid) != me {
            kill(pid, SIGTERM)
            for _ in 0..<30 where kill(pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    static func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(info.pbi_ppid)
    }

    /// The processes running this executable.
    static func processes(at path: String) -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard got > 0 else { return [] }
        return pids.prefix(Int(got)).filter { $0 > 1 && executablePath(of: $0) == path }
    }

    public func terminate(pid: Int32) async {
        // Its Xray when sing-box is gone already, and any an earlier helper
        // left: stopped whatever happens below.
        defer {
            let sidecar = lock.withLock { sidecars.removeValue(forKey: pid) }
            if let sidecar { XraySidecar.stop(sidecar) }
        }
        // Only a sing-box: one that already ended may have handed its PID on.
        guard pid > 1, await isRunning(pid: pid) else { await stopStrayXray(); return }
        if kill(pid, SIGTERM) != 0 { return }
        for _ in 0..<30 {                          // 3 s grace
            if kill(pid, 0) != 0 { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        kill(pid, SIGKILL)
        for _ in 0..<20 where kill(pid, 0) == 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public func isRunning(pid: Int32) async -> Bool {
        // As root, kill(pid, 0) is truthful (a user process probing a root
        // one gets EPERM). Also make sure it is not a reused PID.
        guard pid > 1, kill(pid, 0) == 0 else { return false }
        if lock.withLock({ processes[pid]?.isRunning == true }) { return true }
        return Self.executablePath(of: pid) == paths.singBox.path
    }

    static func executablePath(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? SystemNetwork.cString(buf) : nil
    }

    // MARK: clash API

    static func clashAPI(in config: Data) -> (port: Int, secret: String)? {
        guard let obj = try? JSONSerialization.jsonObject(with: config) as? [String: Any],
              let exp = obj["experimental"] as? [String: Any],
              let clash = exp["clash_api"] as? [String: Any],
              let ctl = clash["external_controller"] as? String,
              let port = ctl.split(separator: ":").last.flatMap({ Int($0) }) else { return nil }
        return (port, clash["secret"] as? String ?? "")
    }

    func request(_ method: String, _ path: String, body: Data? = nil, timeout: Double = 8) async throws -> (Int, Data) {
        guard let api = lock.withLock({ self.api }) else { throw Refused(errorDescription: "sing-box API not configured") }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(api.port)\(path)")!)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(api.secret)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]       // never via a system proxy
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    public func select(_ selector: String, member: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": member])
        let (code, data) = try await request("PUT", "/proxies/\(selector)", body: body)
        guard code == 204 || code == 200 else {
            throw Refused(errorDescription: "sing-box refused the switch (\(code)): \(String(decoding: data, as: UTF8.self))")
        }
    }

    public func isReady() async -> Bool {
        (try? await request("GET", "/version", timeout: 2))?.0 == 200
    }

    public func delay(_ tag: String) async -> Int? {
        // sing-box itself fetches the URL through that outbound. Up to 10 s:
        // a busy server answering slowly is slow, not dead (it may need most
        // of that just to accept the connection). One try: a server counts
        // as down only after two missed checks in a row (the controller).
        let url = "https://www.gstatic.com/generate_204"
        let q = "url=\(url.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? url)&timeout=10000"
        guard let (code, data) = try? await request("GET", "/proxies/\(tag)/delay?\(q)", timeout: 12), code == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ms = (obj["delay"] as? NSNumber)?.intValue, ms > 0 else { return nil }
        return ms
    }

    public func resetConnections() async {
        _ = try? await request("DELETE", "/connections", timeout: 3)
    }


    /// Keep the log bounded, like every log: at 4 MB the current file becomes .1.
    func rotateLog() {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: paths.singBoxLog.path))?[.size] as? NSNumber,
              size.intValue > 4_000_000 else { return }
        let old = paths.singBoxLog.appendingPathExtension("1")
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: paths.singBoxLog, to: old)
    }
}
