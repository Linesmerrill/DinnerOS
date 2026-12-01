import SwiftUI

/// A sheet's confirm action (Save, Add) pinned under its content on the iPhone Duo's cover screen.
///
/// There the top bar's buttons sit in a column beside the page and only show while the page is
/// at its top, so a long form's Save went out of reach once it was scrolled (build 124: Write
/// Your Own, then Edit Recipe and the other long sheets). This keeps a full-width button under
/// the form there, as Start Cooking is (`StartCookingPlacement`). Everywhere else nothing
/// changes: the bar's button stays the one to tap.
struct DSCoverScreenConfirm: ViewModifier {
    let title: String
    var isBusy = false
    var isEnabled = true
    /// False for someone who can't change what the sheet edits: the bar has no button for them either.
    var isShown = true
    let identifier: String
    let action: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var safeArea = EdgeInsets()

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isShown, Self.pins(vertical: verticalSizeClass, safeArea: safeArea) {
                    Button(title, action: action)
                        .buttonStyle(.dsPrimary(fullWidth: true))
                        .disabled(!isEnabled || isBusy)
                        .padding(DS.Space.l)
                        .background(DS.Colors.barBackground)
                        .accessibilityIdentifier(identifier)
                }
            }
            .onGeometryChange(for: EdgeInsets.self) {
                $0.safeAreaInsets
            } action: {
                safeArea = $0
            }
    }

    /// Upright, with the cover screen's button column: one side inset and not the other.
    static func pins(vertical: UserInterfaceSizeClass?, safeArea: EdgeInsets) -> Bool {
        vertical == .regular && StartCookingPlacement.hasSideColumn(safeArea)
    }
}

extension View {
    /// Pins `title` under the content on the iPhone Duo's cover screen, where the bar's own
    /// button scrolls out of reach (`DSCoverScreenConfirm`). Keep the bar's button too.
    func dsCoverScreenConfirm(
        _ title: String, isBusy: Bool = false, isEnabled: Bool = true, isShown: Bool = true, identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        modifier(
            DSCoverScreenConfirm(
                title: title, isBusy: isBusy, isEnabled: isEnabled, isShown: isShown, identifier: identifier,
                action: action))
    }
}

/// The pinned button's identifier, for UI tests (CoverScreenConfirmQATests).
enum CoverScreenConfirmID {
    static let save = "CoverConfirm"
}
