import AppKit
import Observation

/// The menu bar item: its icon, which follows the state, and its menu
/// (`StatusMenu`). The agent's; the app's own only while there is no agent
/// (see `MenuAgentHost`).
@MainActor
public final class StatusItemController {
    private let model: AppModel
    private let item: NSStatusItem
    private let menu: StatusMenu

    public init(model: AppModel, perform: @escaping @MainActor (MenuAction) -> Void) {
        self.model = model
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menu = StatusMenu(model: model, perform: perform)
        item.menu = menu.menu
        menu.button = item.button
        updateIcon()
    }

    /// Closes the menu if it is open (a window or an alert takes over).
    public func close() { menu.close() }

    /// Takes the item out of the menu bar.
    public func remove() {
        menu.close()
        NSStatusBar.system.removeStatusItem(item)
    }

    /// Re-renders the icon whenever the state it shows changes: in the
    /// menu bar's own colour, or tinted (`PhaseLook.tint`).
    private func updateIcon() {
        let (symbol, tint) = withObservationTracking {
            (model.statusSymbol, model.statusIconTint)
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateIcon() }
        }
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Silent Route")
        if let tint {
            image = image?.withSymbolConfiguration(.init(paletteColors: [tint]))
            image?.isTemplate = false
        } else {
            image?.isTemplate = true
        }
        item.button?.image = image
    }
}
