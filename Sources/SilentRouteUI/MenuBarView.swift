import AppKit
import SwiftUI
import VPNCore

extension AppModel {
    /// How the state looks right now (`PhaseLook`), with the active
    /// profile's server names.
    var look: PhaseLook {
        let running = activeProfile?.id ?? library.activeID
        let tunnels = (library.profiles.first { $0.id == running }?.tunnels ?? []) + library.servers
        return PhaseLook(status: shownStatus, helper: helper, otherUser: otherUsersVPN,
                         serverName: { id in tunnels.first { $0.id == id }?.name })
    }

    /// The time and traffic rows (menu and window): from the click on,
    /// with dashes until the numbers come, so their place is there at
    /// once; not while reconnecting (the reason shows there) or off.
    var showsTraffic: Bool {
        guard helper == .ready, !otherUsersVPN else { return false }
        switch shownStatus.phase {
        case .connected, .connecting: return switchShowsOn
        default: return false
        }
    }

    /// The menu's update line: what the updater offers, or the step of the
    /// update under way. In the agent, what the app's updater does.
    public var menuUpdate: MenuMirror.Update {
        if forward != nil { return mirroredUpdate }
        let updater = Updater.shared
        if Preferences.checkForUpdates, let r = updater.available, helper != .notInstalled {
            return .init(available: r.version)
        }
        if case .installing(let step) = updater.state { return .init(installing: step) }
        return .init()
    }

    /// The SF Symbol for the status item.
    public var statusSymbol: String { look.symbol }

    /// The status item's colour; nil: the menu bar's own.
    public var statusIconTint: NSColor? {
        switch look.tint {
        case .blue: .systemBlue
        case .yellow: .systemYellow
        case .orange: .systemOrange
        case nil: nil
        }
    }
}

/// The menu bar icon.
public struct MenuBarIcon: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        Image(systemName: model.look.symbol)
            .accessibilityLabel("Silent Route")
    }
}

/// The top of the menu bar item's menu (`StatusMenu`): the state, the
/// switch, and while connected the time and traffic. The rest of the menu
/// is plain menu items.
public struct MenuBarHeader: View {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        header(model.look)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)
            // Pinned to the top: while the menu catches up with a new height,
            // the top row (the switch) stays put; rows come and go below.
            .frame(minWidth: StatusMenu.width, idealWidth: StatusMenu.width, maxWidth: .infinity,
                   maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ look: PhaseLook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: look.symbol)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(look.iconColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Silent Route").font(.headline)
                    HStack(spacing: 5) {
                        StatusDot(color: look.color, size: 7)
                        Text(statusLine(look)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                PowerSwitch(model: model)
            }
            if let d = look.detail {
                Text(d)
                    .font(.caption)
                    .foregroundStyle(model.status.phase == .reconnecting ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // From the click on, with dashes until the numbers come: the
            // header takes its full height once, not row by row while the
            // menu is open.
            if model.showsTraffic {
                HStack(spacing: 14) {
                    if let since = model.uptimeSince, model.status.phase == .connected {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Label(Format.uptime(since: since, now: ctx.date), systemImage: "clock")
                        }
                    } else {
                        Label("–:––", systemImage: "clock")
                    }
                    let s = model.status.phase == .connected ? model.speed : nil
                    Label(s.map { Format.speed($0.down) } ?? "–", systemImage: "arrow.down")
                    Label(s.map { Format.speed($0.up) } ?? "–", systemImage: "arrow.up")
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .labelStyle(CompactLabel())
                Group {
                    if let t = model.sessionBytes, model.status.phase == .connected {
                        Text("This session: ↓ \(Format.bytes(t.down))  ↑ \(Format.bytes(t.up))")
                    } else {
                        Text("This session: ↓ –  ↑ –")
                    }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Traffic since the VPN connected")
            }
        }
    }

    private func statusLine(_ look: PhaseLook) -> String {
        var parts = [look.title]
        if model.helper == .ready, !model.otherUsersVPN, let p = model.activeProfile,
           model.status.phase != .off || !model.status.killSwitchOn {
            parts.append(p.name)
        }
        return parts.joined(separator: " · ")
    }
}
