import Foundation
import SwiftUI
import Testing
@testable import SilentRouteUI
import VPNCore

/// The icon tells how the VPN is doing at a glance: blue when every route
/// is on its first server, yellow when one is not, the circling arrows
/// while it comes up or reconnects.
@Suite struct PhaseLookTests {
    static let a = UUID(), b = UUID(), r = UUID()

    static func look(_ s: VPNStatus) -> PhaseLook {
        PhaseLook(status: s, helper: .ready, serverName: { $0 == a ? "Main" : nil })
    }

    @Test func comingUp() {
        for s in [VPNStatus(phase: .connecting), VPNStatus(phase: .connected, checkingServers: true)] {
            let l = Self.look(s)
            #expect(l.symbol == "exclamationmark.arrow.triangle.2.circlepath")
            #expect(l.tint == nil)
            #expect(l.color == .yellow)
        }
        #expect(Self.look(VPNStatus(phase: .connected, checkingServers: true)).title == "Checking servers…")
    }

    @Test func allWell() {
        let l = Self.look(VPNStatus(phase: .connected, routes: [RouteState(id: Self.r, via: .server(Self.a), first: Self.a)]))
        #expect(l.symbol == "globe")
        #expect(l.tint == .blue)
        #expect(l.color == .green)
        #expect(l.detail == nil)
    }

    @Test(arguments: [RouteState.Via.server(b), .direct, .blocked])
    func aFirstServerDown(via: RouteState.Via) {
        let l = Self.look(VPNStatus(phase: .connected, routes: [RouteState(id: Self.r, via: via, first: Self.a)]))
        #expect(l.symbol == "globe")
        #expect(l.tint == .yellow)
        #expect(l.color == .yellow)
        #expect(l.title == "Connected")
        let tail = switch via {
        case .server: "backup servers carry the traffic"
        case .direct: "some traffic goes direct"
        case .blocked: "some traffic is blocked"
        }
        #expect(l.detail == "“Main” doesn't answer · \(tail)")
    }

    @Test func reconnecting() {
        let l = Self.look(VPNStatus(phase: .reconnecting, killSwitchOn: true))
        #expect(l.symbol == "exclamationmark.arrow.triangle.2.circlepath")
        #expect(l.tint == .orange)
    }
}
