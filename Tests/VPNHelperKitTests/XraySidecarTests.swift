import Foundation
import Testing
@testable import VPNHelperKit
@testable import VPNRuntime

/// Xray started next to sing-box: ready only once it listens, its end
/// noticed whenever it comes, and the pair stopped together. With a stand-in
/// for Xray (a script listening where the config says).
@Suite(.serialized) struct XraySidecarTests {
    static func fake(_ body: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sr-xray-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("xray")
        try ("#!/bin/sh\n" + body + "\n").write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        return script
    }

    /// A config whose one inbound is on `port`.
    static func config(port: UInt16) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sr-xray-\(UUID().uuidString).json")
        try Data(#"{"inbounds": [{"port": \#(port)}]}"#.utf8).write(to: url)
        return url
    }

    /// Listens (after a moment, as Xray takes one to start) on the port
    /// its config names, taking every connection.
    static let listen = #"""
    exec /usr/bin/python3 -c '
    import json, socket, sys, time
    port = json.load(open(sys.argv[1]))["inbounds"][0]["port"]
    time.sleep(0.3)
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port)); s.listen(16)
    while True: s.accept()[0].close()
    ' "$3"
    """#

    @Test func portsFromTheConfig() {
        let data = Data(#"{"inbounds": [{"port": 1081}, {"port": 1082}], "outbounds": [{"port": 9}]}"#.utf8)
        #expect(XraySidecar.ports(in: data) == [1081, 1082])
        #expect(XraySidecar.ports(in: Data("nonsense".utf8)).isEmpty)
    }

    @Test func readyOnceItListens() async throws {
        let port = LocalPorts.free(1)!.first!
        let ended = Flag()
        let p = try await XraySidecar.start(xray: try Self.fake(Self.listen).path, config: try Self.config(port: port),
                                            directory: FileManager.default.temporaryDirectory, output: .nullDevice,
                                            onExit: { _ in ended.set() })
        #expect(p.isRunning)
        #expect(Probe.portOpen(port))
        XraySidecar.stop(p)
        #expect(!p.isRunning)
        for _ in 0..<100 where !ended.value { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ended.value, "its end is told")
    }

    @Test func oneThatEndsAsItStartsIsAnError() async throws {
        let port = LocalPorts.free(1)!.first!
        await #expect(throws: XraySidecar.Failure.self) {
            _ = try await XraySidecar.start(xray: try Self.fake("echo 'Failed to start: bad config'; exit 23").path,
                                            config: try Self.config(port: port),
                                            directory: FileManager.default.temporaryDirectory, output: .nullDevice)
        }
    }

    @Test func oneThatNeverListensIsStopped() async throws {
        let port = LocalPorts.free(1)!.first!
        let ended = Flag()
        let start = Date()
        await #expect(throws: XraySidecar.Failure.self) {
            _ = try await XraySidecar.start(xray: try Self.fake("exec sleep 30").path, config: try Self.config(port: port),
                                            directory: FileManager.default.temporaryDirectory, output: .nullDevice,
                                            timeout: 1, onExit: { _ in ended.set() })
        }
        #expect(Date().timeIntervalSince(start) < 6)
        for _ in 0..<300 where !ended.value { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ended.value, "the one that hung was stopped")
    }

    // MARK: The pair

    @Test func xraysEndStopsItsSingBox() {
        let stopped = Recorder()
        let run = SingBoxEngine.XrayRun(process: Process()) { stopped.add($0) }
        run.pair(4242)
        #expect(stopped.values.isEmpty)
        run.exited()
        #expect(stopped.values == [4242])
    }

    @Test func anXrayGoneBeforeSingBoxStartsStopsIt() {
        let stopped = Recorder()
        let run = SingBoxEngine.XrayRun(process: Process()) { stopped.add($0) }
        run.exited()
        #expect(stopped.values.isEmpty, "no sing-box yet")
        run.pair(4343)
        #expect(stopped.values == [4343])
    }

    @Test func strayXrayIsNotOneOfOurs() {
        // This test process is no child of itself: an Xray here would be
        // stray. Our own pid's parent is not us.
        #expect(SingBoxEngine.parent(of: getpid()) == getppid())
        #expect(SingBoxEngine.processes(at: "/nonexistent/xray").isEmpty)
        #expect(SingBoxEngine.processes(at: CommandLine.arguments[0]).contains(getpid())
                || SingBoxEngine.executablePath(of: getpid()) != CommandLine.arguments[0])
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    func set() { lock.withLock { v = true } }
    var value: Bool { lock.withLock { v } }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [Int32] = []
    func add(_ x: Int32) { lock.withLock { v.append(x) } }
    var values: [Int32] { lock.withLock { v } }
}
