import SwiftUI
import Testing
import UIKit

@testable import DinnerOS

/// The Appearance setting (issue 3): what each choice maps to, and what the UI tests start in.
struct AppearanceTests {
    @Test func eachChoiceMapsToItsColorScheme() {
        #expect(AppAppearance.device.colorScheme == nil)
        #expect(AppAppearance.light.colorScheme == .light)
        #expect(AppAppearance.dark.colorScheme == .dark)
        #expect(AppAppearance.device.interfaceStyle == .unspecified)
        #expect(AppAppearance.light.interfaceStyle == .light)
        #expect(AppAppearance.dark.interfaceStyle == .dark)
    }

    @Test func choicesShowInOrderWithPlainNames() {
        #expect(AppAppearance.allCases == [.device, .light, .dark])
        #expect(String(localized: AppAppearance.device.title) == "Match device")
        #expect(String(localized: AppAppearance.light.title) == "Light")
        #expect(String(localized: AppAppearance.dark.title) == "Dark")
    }

    @Test func nothingSavedOrSomethingUnknownMatchesTheDevice() {
        #expect(AppAppearance(stored: nil) == .device)
        #expect(AppAppearance(stored: "sepia") == .device)
        #expect(AppAppearance(stored: "light") == .light)
        #expect(AppAppearance(stored: "dark") == .dark)
        #expect(AppAppearance.storageKey == "appearance")
    }

    @Test func theUITestsStartOnMatchDeviceUnlessTheyAsk() {
        #expect(AppAppearance.launchOverride(environment: [:]) == nil)
        #expect(AppAppearance.launchOverride(environment: ["QA_MARKERS": "1"]) == .device)
        #expect(AppAppearance.launchOverride(environment: ["QA_MARKERS": "1", "QA_APPEARANCE": "keep"]) == nil)
        #expect(AppAppearance.launchOverride(environment: ["QA_APPEARANCE": "light"]) == .light)
        #expect(AppAppearance.launchOverride(environment: ["QA_APPEARANCE": "dark"]) == .dark)
        #expect(AppAppearance.launchOverride(environment: ["QA_APPEARANCE": "device"]) == .device)
    }

    @Test func theMarkerNamesWhatTheScreenShows() {
        #expect(AppAppearance.appliedLabel(.light) == "Appearance: Light")
        #expect(AppAppearance.appliedLabel(.dark) == "Appearance: Dark")
    }
}

/// WCAG AA for the design system's main text and background pairs, in light and in dark: 4.5:1
/// for body text, 3:1 for large text and icons (issue 3). Each token is resolved with
/// `UITraitCollection(userInterfaceStyle:)`; a see-through color is laid over what's under it.
@MainActor
struct AppearanceContrastTests {
    /// The accent from the asset catalog: `Color.accentColor` doesn't resolve outside a view.
    private let accent = Color("AccentColor")
    /// Every ratio checked, kept with the results as "contrast.txt".
    private static var log: [String] = []

    private func keepLog(_ name: String) {
        Attachment.record(Self.log.joined(separator: "\n"), named: "contrast-\(name).txt")
        Self.log = []
    }
    private static let styles: [UIUserInterfaceStyle] = [.light, .dark]

    private func resolve(_ color: Color, _ style: UIUserInterfaceStyle, elevated: Bool = false) -> UIColor {
        var traits = UITraitCollection(userInterfaceStyle: style)
        if elevated {
            traits = UITraitCollection(traitsFrom: [traits, UITraitCollection(userInterfaceLevel: .elevated)])
        }
        return UIColor(color).resolvedColor(with: traits)
    }

    private func rgba(_ color: UIColor) -> (Double, Double, Double, Double) {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b), Double(a))
    }

    /// `top` laid over the opaque `bottom`.
    private func composite(_ top: UIColor, over bottom: UIColor) -> (Double, Double, Double) {
        let (r, g, b, a) = rgba(top)
        let (br, bg, bb, _) = rgba(bottom)
        return (r * a + br * (1 - a), g * a + bg * (1 - a), b * a + bb * (1 - a))
    }

    private func luminance(_ rgb: (Double, Double, Double)) -> Double {
        func channel(_ c: Double) -> Double {
            let c = min(max(c, 0), 1)
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(rgb.0) + 0.7152 * channel(rgb.1) + 0.0722 * channel(rgb.2)
    }

    /// The ratio of `text` on `background` (laid over `base` when the background is see-through).
    func contrast(
        _ text: Color, on background: Color, over base: Color = DS.Colors.background, _ style: UIUserInterfaceStyle
    ) -> Double {
        let baseColor = composite(resolve(base, style), over: style == .dark ? .black : .white)
        let back = composite(
            resolve(background, style), over: UIColor(red: baseColor.0, green: baseColor.1, blue: baseColor.2, alpha: 1)
        )
        let backColor = UIColor(red: back.0, green: back.1, blue: back.2, alpha: 1)
        let fore = composite(resolve(text, style), over: backColor)
        let (l1, l2) = (luminance(fore), luminance(back))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func check(
        _ name: String, _ text: Color, on background: Color, over base: Color = DS.Colors.background,
        atLeast minimum: Double
    ) {
        for style in Self.styles {
            let ratio = contrast(text, on: background, over: base, style)
            Self.log.append("\(name) \(style == .dark ? "dark" : "light") \(String(format: "%.2f", ratio))")
            #expect(ratio >= minimum, "\(name) in \(style == .dark ? "dark" : "light") is \(ratio):1")
        }
    }

    @Test func bodyTextPassesOnEveryBackground() {
        let backgrounds: [(String, Color)] = [
            ("background", DS.Colors.background), ("groupedBackground", DS.Colors.groupedBackground),
            ("surface", DS.Colors.surface), ("groupedSurface", DS.Colors.groupedSurface),
        ]
        for (name, background) in backgrounds {
            check("primary on \(name)", Color(.label), on: background, atLeast: 4.5)
            check("secondaryText on \(name)", DS.Colors.secondaryText, on: background, atLeast: 4.5)
            check("quietText on \(name)", DS.Colors.quietText, on: background, atLeast: 4.5)
        }
        check("warningText on background", DS.Colors.warningText, on: DS.Colors.background, atLeast: 4.5)
        for (name, background) in [("background", DS.Colors.background), ("groupedSurface", DS.Colors.groupedSurface)] {
            check("errorText on \(name)", DS.Colors.errorText, on: background, atLeast: 4.5)
            check(
                "errorText on its wash over \(name)", DS.Colors.errorText, on: DS.Colors.errorText.opacity(0.15),
                over: background, atLeast: 4.5)
            check(
                "warningText on its wash over \(name)", DS.Colors.warningText,
                on: DS.Colors.warningText.opacity(0.15), over: background, atLeast: 4.5)
        }
        check("onAccent on accent", DS.Colors.onAccent, on: accent, atLeast: 4.5)
        check(
            "sectionHeaderText on groupedBackground", DS.Colors.sectionHeaderText, on: DS.Colors.groupedBackground,
            atLeast: 4.5)
        check(
            "disabledText on disabledFill", DS.Colors.disabledText, on: DS.Colors.disabledFill, atLeast: 4.5)
        keepLog("body")
    }

    /// The accent, the link blue and the red are system tints on buttons and icons, held to the
    /// large-text and icon level.
    @Test func tintsPassAsIconsAndLargeText() {
        for (name, background) in [("background", DS.Colors.background), ("groupedSurface", DS.Colors.groupedSurface)] {
            check("accent on \(name)", accent, on: background, atLeast: 3)
            check("link on \(name)", DS.Colors.link, on: background, atLeast: 3)
            check("destructive on \(name)", DS.Colors.destructive, on: background, atLeast: 3)
            check("emptyStar on \(name)", DS.Colors.emptyStar, on: background, atLeast: 3)
            check("rating on \(name)", DS.Colors.rating, on: background, atLeast: 3)
        }
        keepLog("tints")
    }

    /// The Recipe card's paper tokens: every text color on the paper and on a box.
    @Test func theCardsPaperTokensPass() {
        let texts: [(String, Color)] = [
            ("cardText", DS.Colors.cardText), ("cardSecondaryText", DS.Colors.cardSecondaryText),
            ("cardStepNumber", DS.Colors.cardStepNumber), ("cardSpice", DS.Colors.cardSpice),
            ("cardTimer", DS.Colors.cardTimer), ("cardLeftovers", DS.Colors.cardLeftovers),
        ]
        for (name, text) in texts {
            check("\(name) on cardPaper", text, on: DS.Colors.cardPaper, over: DS.Colors.cardPaper, atLeast: 4.5)
            check("\(name) on cardBox", text, on: DS.Colors.cardBox, over: DS.Colors.cardBox, atLeast: 4.5)
        }
        check(
            "onAccent on cardStepNumber", DS.Colors.onAccent, on: DS.Colors.cardStepNumber,
            over: DS.Colors.cardStepNumber, atLeast: 4.5)
        // The step you're on, and the cream of Cook To, swap notes and My Notes (light only: dark
        // keeps today's gray fill there), and Save Some for Later's orange wash on the paper.
        for (name, text) in texts {
            check("\(name) on cardCurrent", text, on: DS.Colors.cardCurrent, over: DS.Colors.cardCurrent, atLeast: 4.5)
            let panel = contrast(text, on: DS.Colors.cardPanel, over: DS.Colors.cardPanel, .light)
            Self.log.append("\(name) on cardPanel light \(String(format: "%.2f", panel))")
            #expect(panel >= 4.5, "\(name) on cardPanel in light: \(panel)")
        }
        check(
            "cardLeftovers on its wash", DS.Colors.cardLeftovers, on: Color.orange.opacity(0.12),
            over: DS.Colors.cardPaper, atLeast: 4.5)
        check(
            "cardText on its wash", DS.Colors.cardText, on: Color.orange.opacity(0.12), over: DS.Colors.cardPaper,
            atLeast: 4.5)
        keepLog("card")
    }

    /// Dark keeps today's card: black paper, the system card gray, white text.
    @Test func theCardsDarkValuesMatchTodaysCard() {
        func hex(_ color: Color, _ style: UIUserInterfaceStyle) -> String {
            let (r, g, b, _) = rgba(resolve(color, style))
            return String(
                format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        #expect(hex(DS.Colors.cardPaper, .dark) == hex(DS.Colors.background, .dark))
        #expect(hex(DS.Colors.cardBox, .dark) == hex(DS.Colors.surface, .dark))
        #expect(hex(DS.Colors.cardText, .dark) == "FFFFFF")
        #expect(hex(DS.Colors.cardStepNumber, .dark) == hex(accent, .dark))
        #expect(hex(DS.Colors.cardTimer, .dark) == hex(accent, .dark))
        #expect(hex(DS.Colors.cardSpice, .dark) == hex(DS.Colors.destructive, .dark))
        #expect(hex(DS.Colors.cardLeftovers, .dark) == hex(DS.Colors.warning, .dark))
        // The step you're on: the green wash (`accentFill`, the accent at 15%) on black, as a
        // solid color. The accent by name: the test host's `Color.accentColor` is the system blue.
        let wash = composite(resolve(accent.opacity(0.15), .dark), over: .black)
        let washHex = String(
            format: "%02X%02X%02X", Int((wash.0 * 255).rounded()), Int((wash.1 * 255).rounded()),
            Int((wash.2 * 255).rounded()))
        #expect(hex(DS.Colors.cardCurrent, .dark) == washHex)
        // Light is warm paper, not the plain white screen.
        #expect(hex(DS.Colors.cardPaper, .light) == "F7F2E8")
        #expect(hex(DS.Colors.cardBox, .light) == "FFFCF6")
    }
}
