/// Who this build is: Silent Route, or Silent Route TestBuild — a test
/// build (compiled with SR_TESTBUILD, `scripts/build-app.sh --testbuild`)
/// that is an app of its own, installed next to the release: its own
/// bundle id and settings, helper, LaunchDaemon, files, logs, pf anchors,
/// group and TUN address. Removing one never touches the other, and each
/// takes the other's tunnel for another VPN's.
///
/// `Resources/install-helper.sh` has the same names (build-app.sh writes a
/// TestBuild's in).
public enum Identity {
    #if SR_TESTBUILD
    public static let name = "Silent Route TestBuild"
    public static let bundleID = "org.silentroute.testbuild"
    /// The group sing-box runs with, the one pf's kill switch lets out.
    public static let group = "_silentroutetest"
    static let anchorName = "silentroute-testbuild"
    /// The TUN's /30 (see `SingBoxConfig.tunAddress4`): the release's is
    /// 172.19.0.4/30.
    static let tunNet4 = (base: "172.19.0.8", address: "172.19.0.9", dns: "172.19.0.10")
    static let tunNet6 = (base: "fdfe:dcba:9876::8", address: "fdfe:dcba:9876::9")
    public static let isTestBuild = true
    #else
    public static let name = "Silent Route"
    public static let bundleID = "org.silentroute.app"
    public static let group = "_silentroute"
    static let anchorName = "silentroute"
    static let tunNet4 = (base: "172.19.0.4", address: "172.19.0.5", dns: "172.19.0.6")
    static let tunNet6 = (base: "fdfe:dcba:9876::4", address: "fdfe:dcba:9876::5")
    public static let isTestBuild = false
    #endif

    /// The helper's own folder (root only).
    public static var root: String { "/Library/Application Support/\(name)" }
    /// Root's log folder (helper.log).
    public static var systemLogs: String { "/Library/Logs/\(name)" }
    /// Each user's session logs: `~/Library/Logs/<name>`.
    public static var userLogs: [String] { ["Library", "Logs", name] }
    public static var helperLabel: String { bundleID + ".helper" }
    public static var cliIdentifier: String { bundleID + ".cli" }
    public static var launchDaemonPlist: String { "/Library/LaunchDaemons/\(helperLabel).plist" }
    public static var pfAnchor: String { "com.apple/" + anchorName }
    public static var dnsGuardAnchor: String { "com.apple/\(anchorName)-dns" }
    public static var profileType: String { bundleID + ".profile" }
    /// Its disk images' names: `<releaseName>-<version>.dmg`.
    public static var releaseName: String { name.replacingOccurrences(of: " ", with: "-") }

    /// Whether a release's disk image is this app's — Silent-Route-1.9.3.dmg
    /// is not a TestBuild's, nor Silent-Route-TestBuild-1.9.3.dmg the
    /// release's.
    public static func isOwnImage(_ fileName: String) -> Bool {
        let prefix = releaseName + "-"
        guard fileName.hasPrefix(prefix), fileName.hasSuffix(".dmg") else { return false }
        return fileName.dropFirst(prefix.count).first?.isNumber == true
    }
}
