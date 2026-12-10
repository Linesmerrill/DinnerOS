import SwiftUI
import UIKit

/// Light or dark for the whole app, picked under Household > Appearance (issue 3). Match device,
/// the default, follows the phone's own setting, as the app always did.
///
/// Saved on this device only (`@AppStorage(AppAppearance.storageKey)`), and applied once at the
/// root (`appAppearance()`), so every screen, sheet, full-screen cover and the Copied HUD's own
/// window change together.
nonisolated enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case device
    case light
    case dark

    /// The `UserDefaults` key the choice is saved under.
    static let storageKey = "appearance"

    var id: String { rawValue }

    /// The choice as the picker shows it.
    var title: LocalizedStringResource {
        switch self {
        case .device: "Match device"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// What `.preferredColorScheme` gets: nil follows the device.
    var colorScheme: ColorScheme? {
        switch self {
        case .device: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// The same for UIKit windows.
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .device: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// The saved choice, Match device for nothing saved or a value this version doesn't know.
    init(stored: String?) {
        self = stored.flatMap(AppAppearance.init(rawValue:)) ?? .device
    }

    /// The choice the UI tests start the app with (`QA_APPEARANCE`): "light", "dark" or "device"
    /// save that choice, "keep" keeps what's saved. Any other run from the tests (`QA_MARKERS=1`)
    /// starts on Match device, so a test that changed it never leaves the next one in the wrong
    /// appearance: the light and dark configs set the simulator's own appearance. nil leaves the
    /// saved choice alone.
    static func launchOverride(environment: [String: String]) -> AppAppearance? {
        switch environment["QA_APPEARANCE"] {
        case "light": .light
        case "dark": .dark
        case "device": .device
        case "keep": nil
        default: environment["QA_MARKERS"] == "1" ? .device : nil
        }
    }

    /// What the UI tests read on the Appearance row: the appearance the screen actually shows.
    static func appliedLabel(_ scheme: ColorScheme) -> String {
        scheme == .dark ? "Appearance: Dark" : "Appearance: Light"
    }

    /// The identifier of that marker.
    static let appliedMarker = "appearance.applied"
}

/// The Appearance choice as a picker: a menu row in a list (Household). The Recipe card's Aa
/// menu lists the same choices as buttons, as a Picker inside its `Menu` left Dark doing nothing.
struct AppearancePicker<Label: View>: View {
    @AppStorage(AppAppearance.storageKey) private var stored = AppAppearance.device.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let label: () -> Label

    var body: some View {
        Picker(selection: selection) {
            ForEach(AppAppearance.allCases) { appearance in
                Text(appearance.title).tag(appearance)
            }
        } label: {
            label()
        }
        .accessibilityIdentifier("appearance.picker")
        .qaMarker(
            AppAppearance.appliedMarker, label: AppAppearance.appliedLabel(colorScheme), isShown: true, behind: true)
    }

    private var selection: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(stored: stored) },
            set: { stored = $0.rawValue })
    }
}

extension AppearancePicker where Label == Text {
    init() {
        self.init { Text("Appearance") }
    }
}

extension View {
    /// Shows the app in the saved Appearance: once, at the root.
    func appAppearance() -> some View {
        modifier(AppAppearanceModifier())
    }
}

private struct AppAppearanceModifier: ViewModifier {
    @AppStorage(AppAppearance.storageKey) private var stored = AppAppearance.device.rawValue

    func body(content: Content) -> some View {
        let appearance = AppAppearance(stored: stored)
        content
            .preferredColorScheme(appearance.colorScheme)
            // Every window in the scene too: sheets and covers follow their window, the Copied
            // HUD has its own, and a window's override is the one way back to Match device that
            // takes effect at once (a preferred scheme set back to nil can linger).
            .background(AppearanceWindowStyler(style: appearance.interfaceStyle))
    }
}

/// Sets the override on every window in its scene.
private struct AppearanceWindowStyler: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StylerView {
        let view = StylerView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.style = style
        return view
    }

    func updateUIView(_ uiView: StylerView, context: Context) {
        uiView.style = style
    }

    final class StylerView: UIView {
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { if style != oldValue { apply() } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
            // The Copied HUD's window is made as the root first appears: catch it on the next turn.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        /// Each window, and every screen presented in it: an open cover or sheet kept the light
        /// it was shown in when Dark was picked from it, though Dark was saved, as the scheme
        /// SwiftUI gives a presented screen didn't follow from Light to Dark (build 145's QA,
        /// the Recipe card's Aa menu).
        private func apply() {
            guard let scene = window?.windowScene else { return }
            for window in scene.windows {
                if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
                var controller = window.rootViewController
                while let shown = controller {
                    if shown.overrideUserInterfaceStyle != style { shown.overrideUserInterfaceStyle = style }
                    controller = shown.presentedViewController
                }
            }
        }
    }
}
