import Foundation
import Testing
@testable import VPNCore

/// The release's names, as earlier versions installed them: a change here
/// would orphan an installed helper (Resources/install-helper.sh has the
/// same). A TestBuild's are checked on its build (build-app.sh).
struct IdentityTests {
    @Test func releaseNamesAreUnchanged() {
        #expect(!Identity.isTestBuild)
        #expect(Identity.name == "Silent Route")
        #expect(Identity.bundleID == "org.silentroute.app")
        #expect(Identity.root == "/Library/Application Support/Silent Route")
        #expect(Identity.systemLogs == "/Library/Logs/Silent Route")
        #expect(Identity.userLogs == ["Library", "Logs", "Silent Route"])
        #expect(Identity.helperLabel == "org.silentroute.app.helper")
        #expect(Identity.cliIdentifier == "org.silentroute.app.cli")
        #expect(Identity.launchDaemonPlist == "/Library/LaunchDaemons/org.silentroute.app.helper.plist")
        #expect(Identity.group == "_silentroute")
        #expect(Identity.pfAnchor == "com.apple/silentroute")
        #expect(Identity.dnsGuardAnchor == "com.apple/silentroute-dns")
        #expect(Identity.profileType == "org.silentroute.app.profile")
        #expect(Identity.releaseName == "Silent-Route")
        #expect(SingBoxConfig.tunAddress4 == "172.19.0.5/30")
        #expect(SingBoxConfig.tunAddress6 == "fdfe:dcba:9876::5/126")
        #expect(SingBoxConfig.tunDNS == "172.19.0.6")
    }

    /// The installer reads the same names from its own lines; the build of a
    /// TestBuild rewrites exactly those.
    @Test func installerHasTheSameNames() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Resources/install-helper.sh"), encoding: .utf8)
        for line in ["NAME=\"\(Identity.name)\"", "BUNDLE_ID=\"\(Identity.bundleID)\"", "GROUP=\"\(Identity.group)\"",
                     "ANCHOR_NAME=\"silentroute\"", "CLI_LINK=\"sroute\"",
                     "ROOT=\"/Library/Application Support/$NAME\"", "LABEL=\"$BUNDLE_ID.helper\""] {
            #expect(script.split(separator: "\n").contains(Substring(line)), "\(line)")
        }
    }
}
