import Foundation

/// Xray next to a sing-box (`XrayConfig`): started first, and ready once it
/// listens on every port of its config — sing-box's servers there would
/// otherwise look dead for their first check. Shared by the helper's engine
/// and the server check.
public enum XraySidecar {
    public struct Failure: Error, LocalizedError {
        public var errorDescription: String?
    }

    /// The ports Xray's inbounds listen on.
    public static func ports(in config: Data) -> [UInt16] {
        guard let obj = try? JSONSerialization.jsonObject(with: config) as? [String: Any],
              let inbounds = obj["inbounds"] as? [[String: Any]] else { return [] }
        return inbounds.compactMap { ($0["port"] as? NSNumber).map { UInt16(truncating: $0) } }
    }

    /// Starts Xray: `launcher` (the helper's trampoline, or nothing) and then
    /// `xray run -c <config>`. Returns once every port answers; an Xray that
    /// ends first, or is not up within `timeout`, is stopped and its end
    /// thrown. `onExit` is called once it ends, whenever that is (set before
    /// it starts, so no end is missed).
    public static func start(xray: String, config: URL, launcher: [String] = [], directory: URL,
                             output: FileHandle, timeout: TimeInterval = 10,
                             onExit: (@Sendable (Process) -> Void)? = nil) async throws -> Process {
        let ports = ports(in: (try? Data(contentsOf: config)) ?? Data())
        let p = Process()
        let argv = launcher + [xray, "run", "-c", config.path]
        p.executableURL = URL(fileURLWithPath: argv[0])
        p.arguments = Array(argv.dropFirst())
        p.currentDirectoryURL = directory
        p.standardOutput = output
        p.standardError = output
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = onExit
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while !ports.allSatisfy(Probe.portOpen) {
            guard p.isRunning else {
                throw Failure(errorDescription: "Xray ended as it started (status \(p.terminationStatus))")
            }
            guard Date() < deadline else {
                stop(p)
                throw Failure(errorDescription: "Xray did not open its ports within \(Int(timeout)) s")
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return p
    }

    /// SIGTERM, then SIGKILL after 3 s; returns when it is gone.
    public static func stop(_ p: Process) { Probe.stop(p) }
}
