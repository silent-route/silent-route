import Foundation
import Testing
@testable import SilentRouteUI
import VPNCore
import VPNIPC

/// A helper that starts slowly: a start reaches it a moment after it is
/// sent, then connects when told to; a stop cancels it.
fileprivate actor SlowHelper {
    var phase: VPNPhase = .off
    var log: [String] = []
    private var release: CheckedContinuation<Void, Never>?
    private var mayConnect = false

    func handle(_ r: IPC.Request) async -> IPC.Response {
        switch r {
        case .start:
            try? await Task.sleep(for: .milliseconds(150))   // on its way
            log.append("start")
            phase = .connecting
            if !mayConnect { await withCheckedContinuation { release = $0 } }
            if phase == .connecting { phase = .connected }
        case .stop:
            log.append("stop")
            phase = .off
            release?.resume()
            release = nil
        default: break
        }
        return IPC.Response(status: VPNStatus(phase: phase))
    }

    func connect() {
        mayConnect = true
        release?.resume()
        release = nil
    }
}

fileprivate struct SlowBackend: HelperBackend {
    let helper: SlowHelper
    var isInstalled: Bool { true }
    func send(_ request: IPC.Request) async throws -> IPC.Response { await helper.handle(request) }
}

@MainActor @Suite struct PowerSwitchTests {
    let profile = Profile(name: "Home")

    fileprivate func model(_ helper: SlowHelper) -> AppModel {
        AppModel(preview: SlowBackend(helper: helper), helper: .ready, status: VPNStatus(phase: .off),
                 library: ProfileLibrary(profiles: [profile], activeID: profile.id))
    }

    func until(_ ok: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !ok() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ok())
    }

    /// On at once, grey while it comes up, in colour once connected.
    @Test func movesAtOnceAndLightsUpWhenConnected() async throws {
        let helper = SlowHelper()
        let m = model(helper)
        let on = Task { await m.setOn(true) }
        try await until { m.switchTarget == true }
        #expect(m.switchShowsOn)
        #expect(!m.switchIsLit)
        #expect(m.switchTakesClicks)          // a click cancels
        await helper.connect()
        await on.value
        await m.refresh()
        #expect(m.status.phase == .connected)
        #expect(m.switchShowsOn && m.switchIsLit)
    }

    /// A quick second click cancels the start, and its stop never
    /// overtakes the start on the way to the helper.
    @Test func aSecondClickCancelsAfterTheStartArrives() async throws {
        let helper = SlowHelper()
        let m = model(helper)
        let on = Task { await m.setOn(true) }
        try await until { m.switchTarget == true }
        // The second click (as from the menu bar agent, which sets the
        // target at once): off from that moment, whatever the first does.
        m.setOnFromMenu(false)
        #expect(m.switchTarget == false)
        #expect(!m.switchShowsOn)
        await on.value
        try await until { m.switchTarget == nil }
        #expect(await helper.log == ["start", "stop"])
        #expect(m.status.phase == .off)
        #expect(m.switchTarget == nil && !m.switchShowsOn)
    }
}
