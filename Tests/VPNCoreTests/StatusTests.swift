import Foundation
import Testing
@testable import VPNCore

@Suite struct StatusTests {
    static let a = UUID(), b = UUID(), r1 = UUID(), r2 = UUID()

    /// A helper from before these fields: its status still reads, as not
    /// checking and with nothing known to be off its first server.
    @Test func readsAnOlderHelpersStatus() throws {
        let json = """
        {"phase":"connected","killSwitchOn":true,"reconnectAttempts":0,"servers":[],
         "routes":[{"id":"\(Self.r1.uuidString)","via":{"server":{"_0":"\(Self.b.uuidString)"}}}],"captivePortal":false}
        """
        let s = try JSONDecoder().decode(VPNStatus.self, from: Data(json.utf8))
        #expect(s.phase == .connected)
        #expect(!s.checkingServers)
        #expect(s.routes.first?.first == nil)
        #expect(s.routesOffTheirFirstServer.isEmpty)
    }

    @Test func roundTrips() throws {
        let s = VPNStatus(phase: .connected, routes: [RouteState(id: Self.r1, via: .blocked, first: Self.a)], checkingServers: true)
        #expect(try JSONDecoder().decode(VPNStatus.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func offTheFirstServer() {
        var s = VPNStatus(phase: .connected, routes: [
            RouteState(id: Self.r1, via: .server(Self.a), first: Self.a),
            RouteState(id: Self.r2, via: .server(Self.b), first: Self.a),
        ])
        #expect(s.routesOffTheirFirstServer.map(\.id) == [Self.r2])
        s.checkingServers = true
        #expect(s.routesOffTheirFirstServer.isEmpty, "not known yet while checking")
        s.checkingServers = false
        s.phase = .reconnecting
        #expect(s.routesOffTheirFirstServer.isEmpty)
    }
}
