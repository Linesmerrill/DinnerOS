import SwiftUI

/// The search bar pinned at the top of a list, so it's there without scrolling. Matching is
/// `FuzzySearch`'s.
struct DSSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    var focus: FocusState<Bool>.Binding?
    /// The capsule's color. On a grouped list's gray, pass `DS.Colors.fill` so it shows.
    var fill: Color = DS.Colors.surface

    init(
        _ prompt: LocalizedStringKey, text: Binding<String>, focus: FocusState<Bool>.Binding? = nil,
        fill: Color = DS.Colors.surface
    ) {
        self.prompt = prompt
        _text = text
        self.focus = focus
        self.fill = fill
    }

    /// The accessibility identifier every pinned search field has, for UI tests.
    static let identifier = "PinnedSearchField"

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(DS.Colors.secondaryText)
                .accessibilityHidden(true)
            field
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier(Self.identifier)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .background(fill, in: .capsule)
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.s)
    }

    @ViewBuilder
    private var field: some View {
        if let focus {
            TextField(prompt, text: $text).focused(focus)
        } else {
            TextField(prompt, text: $text)
        }
    }
}

/// Typing pauses this long before a search runs.
extension DS {
    static let searchDebounce = Duration.milliseconds(150)
}
