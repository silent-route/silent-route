import SwiftUI

/// The VPN's on/off switch (the menu bar menu and the main window). It
/// moves as soon as it is clicked; on, it stays grey until the tunnel is
/// up, then takes the accent colour — so a slow start looks like one, not
/// like a click that missed.
///
/// The grey is the darkest the system's switch takes as a tint (lighter
/// ones and transparency it ignores). The background-window look would
/// match "not yet" better, but a switch is drawn that way only by the
/// state of its window: nothing in SwiftUI or AppKit asks for it.
struct PowerSwitch: View {
    let model: AppModel

    var body: some View {
        Toggle("", isOn: Binding(get: { model.switchShowsOn }, set: { on in Task { await model.setOn(on) } }))
            .toggleStyle(.switch)
            .labelsHidden()
            .tint(model.switchIsLit ? Color.accentColor : Color(nsColor: .systemGray))
            .disabled(!model.switchTakesClicks)
            .animation(.easeInOut(duration: 0.2), value: model.switchIsLit)
            .accessibilityLabel("VPN")
            .accessibilityValue(model.switchShowsOn && !model.switchIsLit ? "Connecting" : model.switchShowsOn ? "On" : "Off")
    }
}
