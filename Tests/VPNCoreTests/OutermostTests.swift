import Foundation
import Testing
@testable import VPNCore

/// Networks inside others go; the rest stay. Fast enough for a country's
/// worth of networks, which every start goes through.
@Suite struct OutermostTests {
    static func nets(_ s: [String]) -> [IPNetwork] { s.compactMap(IPNetwork.init) }

    @Test func dropsWhatIsInside() {
        let all = SingBoxConfig.union([UUID(): Self.nets([
            "10.0.0.0/8", "10.1.0.0/16", "10.1.2.0/24", "11.0.0.0/24", "11.0.0.0/25", "11.0.1.0/24",
            "192.168.1.0/24", "fc00::/7", "fd12::/16", "2001:db8::/32", "2001:db8:1::/48",
        ])])
        #expect(SingBoxConfig.outermost(all).map(\.description) ==
                ["10.0.0.0/8", "11.0.0.0/24", "11.0.1.0/24", "192.168.1.0/24", "2001:db8::/32", "fc00::/7"])
    }

    /// The same as comparing every pair, on random networks.
    @Test func agreesWithPairwise() {
        var g = SystemRandomNumberGenerator()
        let raw = (0..<600).map { _ in
            "\(UInt8.random(in: 1...3, using: &g)).\(UInt8.random(in: 0...3, using: &g)).\(UInt8.random(in: 0...255, using: &g)).0/\(Int.random(in: 8...24, using: &g))"
        }
        let all = SingBoxConfig.union([UUID(): Self.nets(raw)])
        let pairwise = all.filter { n in !all.contains { $0 != n && $0.contains(n) } }
        #expect(SingBoxConfig.outermost(all) == pairwise)
    }

    @Test func aCountryIsQuick() {
        let raw = (0..<40_000).map { i in "\(1 + i / 65_536 % 200).\(i / 256 % 256).\(i % 256).0/24" }
        let all = SingBoxConfig.union([UUID(): Self.nets(raw) + SingBoxConfig.localExclusions])
        let start = Date()
        #expect(SingBoxConfig.outermost(all).count >= 40_000)
        // Well under a second here; the pairwise way took minutes for as
        // many. The bound only has to tell the two apart, on a busy CI
        // machine and in a debug build too.
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
