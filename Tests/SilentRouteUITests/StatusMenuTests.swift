import AppKit
import Observation
import SwiftUI
import Testing
@testable import SilentRouteUI
import VPNCore
import VPNIPC

@MainActor @Observable private final class Rows {
    var more = false
}

private struct Grows: View {
    let rows: Rows
    var body: some View {
        VStack(alignment: .leading) {
            Text("State")
            if rows.more {
                Text("Traffic")
                Text("This session")
            }
        }
        .frame(width: 200, alignment: .leading)
    }
}

/// The menu's header learns of a new height from the view itself: rows
/// that appear a moment after the state (the traffic) are made room for,
/// though nothing the menu's items read has changed.
@MainActor @Suite struct StatusMenuTests {
    @Test func aViewThatGrowsSaysSo() async throws {
        let rows = Rows()
        let view = SizeReportingView(rootView: Grows(rows: rows))
        view.sizingOptions = [.intrinsicContentSize]
        view.frame.size = view.fittingSize
        let before = view.frame.height
        var told = 0
        view.resized = {
            told += 1
            view.frame.size = view.fittingSize
        }
        rows.more = true
        for _ in 0..<20 where view.frame.height == before {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(told > 0)
        #expect(view.frame.height > before)
    }

    /// The header is as wide as the menu is by default, whatever it says:
    /// a long line wraps instead of widening the menu.
    @Test func aLongLineWrapsInsteadOfWidening() {
        struct Quiet: HelperBackend {
            var isInstalled: Bool { true }
            func send(_ request: IPC.Request) async throws -> IPC.Response { IPC.Response() }
        }
        let status = VPNStatus(phase: .off,
                               lastError: String(repeating: "a long reason why ", count: 20), reconnectAttempts: 4)
        let model = AppModel(preview: Quiet(), helper: .ready, status: status,
                             library: ProfileLibrary(profiles: [Profile(name: "Home")]))
        let view = NSHostingView(rootView: MenuBarHeader(model: model))
        view.sizingOptions = [.intrinsicContentSize]
        #expect(view.fittingSize.width == StatusMenu.width)
        #expect(view.intrinsicContentSize.width == StatusMenu.width)
    }

    /// In a frame taller than it needs (the menu has not caught up yet),
    /// the header keeps its first row at the top instead of centring.
    @Test func theTopRowStaysAtTheTop() {
        struct Quiet: HelperBackend {
            var isInstalled: Bool { true }
            func send(_ request: IPC.Request) async throws -> IPC.Response { IPC.Response() }
        }
        let model = AppModel(preview: Quiet(), helper: .ready, status: VPNStatus(phase: .off),
                             library: ProfileLibrary(profiles: [Profile(name: "Home")]))
        let view = NSHostingView(rootView: MenuBarHeader(model: model))
        let natural = view.fittingSize
        #expect(natural.height < 100)
        func topOfContent(in height: CGFloat) -> CGFloat? {
            view.frame = NSRect(x: 0, y: 0, width: natural.width, height: height)
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            // The first row from the top with anything drawn in it.
            for y in 0..<rep.pixelsHigh {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 {
                    return CGFloat(y) / CGFloat(rep.pixelsHigh) * height
                }
            }
            return nil
        }
        let snug = topOfContent(in: natural.height)
        let tall = topOfContent(in: natural.height + 60)
        #expect(snug != nil && tall != nil)
        if let snug, let tall { #expect(abs(tall - snug) < 2) }
    }
}
