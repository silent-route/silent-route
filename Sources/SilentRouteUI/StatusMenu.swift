import AppKit
import Observation
import OSLog
import SwiftUI

/// The menu bar item's menu. A real menu, as the system's own (Wi-Fi,
/// Bluetooth) are: macOS highlights the item, places the menu, keeps the
/// menu bar over a full-screen app while it is open, and takes the keyboard
/// — on every version, including macOS 26, where the item's button is drawn
/// by another process and a window of ours could not do any of it.
///
/// The header (state, switch, traffic) is a view; the rest are menu items,
/// rebuilt before the menu opens and whenever what they show changes while
/// it is open.
@MainActor
public final class StatusMenu: NSObject, NSMenuDelegate {
    /// The header's width; the menu is as wide.
    static let width: CGFloat = 300

    public let menu = NSMenu()
    /// The menu bar item's button, for the log: where the menu opens
    /// against where the item is.
    weak var button: NSStatusBarButton?
    private let model: AppModel
    /// What the menu's clicks ask of the app: done here, or in the agent
    /// sent to the app (`MenuAction`).
    private let perform: @MainActor (MenuAction) -> Void
    private let header = NSMenuItem()
    private let headerView: SizeReportingView<MenuBarHeader>
    /// Bumped on every rebuild: a change seen by an older one is stale.
    private var generation = 0
    /// The items' signatures as last put in the menu.
    private var shown: [String] = []

    public init(model: AppModel, perform: @escaping @MainActor (MenuAction) -> Void) {
        self.model = model
        self.perform = perform
        headerView = SizeReportingView(rootView: MenuBarHeader(model: model))
        super.init()
        headerView.sizingOptions = [.intrinsicContentSize]
        headerView.frame.size = headerView.fittingSize
        // As wide as the menu, which an item's long title can widen: the
        // switch stays at its edge.
        headerView.autoresizingMask = [.width]
        // Whatever does not fit yet is cut off, never drawn over the items
        // below.
        headerView.clipsToBounds = true
        headerView.resized = { [weak self] in self?.fitHeader() }
        header.view = headerView
        menu.delegate = self
        menu.autoenablesItems = false
        rebuild()
    }

    /// Closes the menu if it is open (a window or an alert takes over).
    public func close() { menu.cancelTracking() }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        Self.log.info("menu needs update")
        // The theme as Settings have it now (the agent's are the app's).
        Preferences.applyAppearance()
        rebuild()
    }

    public func menuWillOpen(_ menu: NSMenu) {
        let mouse = NSEvent.mouseLocation
        Self.log.info("menu opens, mouse \(Int(mouse.x), privacy: .public),\(Int(mouse.y), privacy: .public) on screen \(Self.screen(of: mouse), privacy: .public); screens \(NSScreen.screens.map { "\($0.frame)" }.joined(separator: " "), privacy: .public)")
        // Where the menu's window is once it is up.
        RunLoop.current.perform(inModes: [.eventTracking, .common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let w = self?.headerView.window else { return Self.log.info("menu window: none") }
                if let item = self?.button?.window?.frame {
                    Self.log.info("menu bar item \("\(item)", privacy: .public)")
                }
                Self.log.info("menu window \("\(w.frame)", privacy: .public) on screen \(w.screen.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? -1, privacy: .public), visible \(w.isVisible, privacy: .public), on active space \(w.isOnActiveSpace, privacy: .public), level \(w.level.rawValue, privacy: .public), behavior \(w.collectionBehavior.rawValue, privacy: .public), app policy \(NSApp.activationPolicy().rawValue, privacy: .public)")
            }
        }
    }

    private static func screen(of p: NSPoint) -> Int {
        NSScreen.screens.firstIndex { NSMouseInRect(p, $0.frame, false) } ?? -1
    }

    public func menuDidClose(_ menu: NSMenu) { Self.log.info("menu closed") }

    /// Whether a click on the icon reaches the menu, and on which screen:
    /// `log stream --level info --predicate 'subsystem == "org.silentroute.app"'`
    /// (info messages are hidden without `--level info`; `log show` needs `--info`).
    static let log = Logger(subsystem: "org.silentroute.app", category: "menu")

    // MARK: Items

    private func rebuild() {
        generation += 1
        let mine = generation
        let items = withObservationTracking {
            build()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == mine else { return }
                self.rebuild()
            }
        }
        fitHeader()
        // The state changes often (a server's latency); the items are
        // replaced only when what they show does, so the one under the
        // pointer stays highlighted.
        let shown = items.map(Self.signature)
        guard menu.items.first !== header || shown != self.shown else { return }
        self.shown = shown
        if menu.items.first !== header { menu.items = [header] }
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        for i in items { menu.addItem(i) }
    }

    /// The header grows and shrinks with what it shows (the traffic while
    /// on); the menu takes its new height. Its width is the menu's.
    private func fitHeader() {
        let height = headerView.fittingSize.height
        guard headerView.frame.height != height else { return }
        headerView.frame.size.height = height
        if menu.items.first === header { menu.itemChanged(header) }
    }

    /// What an item shows and does, to tell whether it changed.
    private static func signature(_ i: NSMenuItem) -> String {
        "\(i.isSeparatorItem)|\(i.title)|\(i.representedObject.map { "\($0)" } ?? "")|\(i.state.rawValue)|\(i.isEnabled)|\(i.keyEquivalent)|\(i.toolTip ?? "")"
    }

    private func build() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        func section(_ new: [NSMenuItem]) {
            guard !new.isEmpty else { return }
            items.append(.separator())
            items += new
        }
        let changing = model.busy || [.connecting, .stopping].contains(model.status.phase)

        switch model.helper {
        case .ready:
            // The profiles in a submenu, the menu's own drop-down: the menu
            // stays short however many there are.
            if model.library.profiles.isEmpty {
                section([item("Create Profile…", symbol: "plus") { [weak self] in self?.perform(.openMain) }])
            } else {
                let active = model.library.activeID ?? model.library.profiles[0].id
                let list = NSMenu()
                for p in model.library.profiles {
                    let i = item(p.name) { [weak self] in Task { await self?.model.activate(p.id) } }
                    i.representedObject = p.id
                    i.state = p.id == active ? .on : .off
                    i.isEnabled = !changing
                    list.addItem(i)
                }
                let name = model.library.profiles.first { $0.id == active }?.name ?? ""
                let profiles = NSMenuItem(title: "Profile: \(name)", action: nil, keyEquivalent: "")
                profiles.image = NSImage(systemSymbolName: "person.crop.rectangle.stack", accessibilityDescription: nil)
                // Its signature (see `signature`) changes with the list.
                profiles.representedObject = list.items.map { "\($0.title)\($0.state.rawValue)\($0.isEnabled)" }.joined(separator: "|")
                profiles.submenu = list
                section([profiles])
            }
            if model.helperOutdated {
                section([item("Update Helper to This Version…", symbol: "arrow.triangle.2.circlepath", enabled: !model.busy) { [weak self] in
                    Task { await self?.model.installHelper() }
                }])
            }
        case .unknown:
            break
        case .notInstalled, .broken:
            let title = model.helper == .notInstalled ? "Install Helper…" : model.helperOutdated ? "Update Helper…" : "Reinstall Helper…"
            section([item(title, symbol: "arrow.down.app", enabled: !model.busy) { [weak self] in
                Task { await self?.model.installHelper() }
            }])
        }

        if model.captivePending {
            section([
                text("This Wi-Fi needs a login", symbol: "wifi.exclamationmark",
                     detail: "Everything stays blocked until you log in. Only the login window goes out directly."),
                item("Open Login Page…") { [weak self] in self?.perform(.captiveLogin) },
            ])
        }

        if let n = model.notice {
            section([text(n.text, color: n.isError ? .systemRed : .secondaryLabelColor)])
        }

        let update = model.menuUpdate
        if let version = update.available {
            section([item("Update to \(version)…", symbol: "arrow.down.circle") { [weak self] in self?.perform(.installUpdate) }])
        } else if let step = update.installing {
            section([view(title: step, ProgressView { Text(step).font(.callout) }.progressViewStyle(.linear))])
        }

        let quit = Preferences.quit
        let quitItem = item(quit == .keepRunning || !model.isOn ? "Quit" : "Disconnect and Quit", symbol: "power", key: "q") { [weak self] in
            self?.perform(.quit)
        }
        quitItem.toolTip = quit == .keepRunning ? "The VPN keeps running without the app"
            : "The VPN turns off and the network goes back to normal"
        let restore = item("Emergency Restore…", symbol: "cross.case", key: "\u{8}", enabled: model.canTurnOff) { [weak self] in
            self?.perform(.emergencyRestore)
        }
        restore.keyEquivalentModifierMask = [.command, .shift]
        section([
            item("Open Silent Route", symbol: "macwindow", key: "o") { [weak self] in self?.perform(.openMain) },
            restore,
            quitItem,
        ])
        return items
    }

    private func item(_ title: String, symbol: String? = nil, key: String = "", enabled: Bool = true,
                      _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let i = ActionItem(title: title, action: action)
        i.keyEquivalent = key
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        i.isEnabled = enabled
        return i
    }

    /// Text to read, not to choose: as wide as the menu, wrapped.
    private func text(_ title: String, symbol: String? = nil, detail: String? = nil, color: NSColor = .labelColor) -> NSMenuItem {
        view(title: "\(title)|\(detail ?? "")|\(color)", VStack(alignment: .leading, spacing: 4) {
            if let symbol {
                Label(title, systemImage: symbol).font(.callout.weight(.semibold))
            } else {
                Text(title).font(.callout).foregroundStyle(Color(nsColor: color))
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true))
    }

    private func view(title: String = "", _ content: some View) -> NSMenuItem {
        let host = NSHostingView(rootView: content
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(minWidth: Self.width, idealWidth: Self.width, maxWidth: .infinity, alignment: .leading))
        host.frame.size = host.fittingSize
        host.autoresizingMask = [.width]
        let i = NSMenuItem()
        i.title = title
        i.view = host
        return i
    }
}

/// A hosting view that says when what it shows needs another size —
/// whatever changed it, not only what the menu's items depend on — in the
/// same pass that lays the new content out, before it is drawn.
@MainActor
final class SizeReportingView<Content: View>: NSHostingView<Content> {
    var resized: (@MainActor () -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        resized?()
    }
}

/// A menu item that runs a closure.
@MainActor
private final class ActionItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, action: @escaping @MainActor () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
