import Foundation
import Testing
@testable import SilentRouteUI
import VPNCore
import VPNIPC

/// The line under the switch says how the last action went: an error
/// until the next action (or until closed), a success for a moment.
@MainActor @Suite(.serialized) struct NoticeTests {
    struct Quiet: HelperBackend {
        var isInstalled: Bool { true }
        func send(_ request: IPC.Request) async throws -> IPC.Response { IPC.Response() }
    }

    static func model(_ phase: VPNPhase = .off) -> AppModel {
        let p = Profile(name: "Home")
        return AppModel(preview: Quiet(), helper: .ready, status: VPNStatus(phase: phase),
                        library: ProfileLibrary(profiles: [p, Profile(name: "Work")], activeID: p.id))
    }

    @Test func aSuccessGoesAfterAMoment() async throws {
        let m = Self.model()
        AppModel.noticeSeconds = 0.05
        defer { AppModel.noticeSeconds = 6 }
        m.notice = .init("Imported", isError: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.notice == nil)
    }

    @Test func anErrorStaysUntilTheNextAction() async throws {
        let m = Self.model()
        AppModel.noticeSeconds = 0.05
        defer { AppModel.noticeSeconds = 6 }
        m.notice = .init("Something failed", isError: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.notice?.text == "Something failed")
        await m.delete(m.library.profiles[1].id)
        #expect(m.notice == nil, "a new action clears the last one's outcome")
    }

    /// The profile the VPN runs cannot be deleted; any other can.
    @Test func theProfileInUse() {
        let on = Self.model(.connected), off = Self.model()
        let active = on.library.activeID!, other = on.library.profiles[1].id
        #expect(on.inUse(active))
        #expect(!on.inUse(other))
        #expect(!off.inUse(off.library.activeID!))
    }
}

/// ⌘⌫, then Return: the confirmation's Delete is its default button, as
/// laid out (NSAlert takes Return from a button marked destructive).
@MainActor @Test func returnConfirmsADeletion() {
    let alert = MainWindow.deleteAlert("Work")
    alert.layout()
    let delete = alert.buttons[0]
    #expect(delete.title == "Delete")
    #expect(delete.keyEquivalent == "\r")
    #expect(alert.window.defaultButtonCell === delete.cell)
    #expect(delete.bezelColor == .systemRed, "red, as a destructive button")
    #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
}
