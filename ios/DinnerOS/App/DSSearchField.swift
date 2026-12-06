import SwiftUI

/// The search bar pinned at the top of a list, so it's there without scrolling. Matching is
    /// `FuzzySearch`'s.
struct DSSearchField: View {
        let prompt: LocalizedStringKey
        @Binding var text: String
        var focus: FocusState<Bool>.Binding?

        init(_ prompt: LocalizedStringKey, text: Binding<String>, focus: FocusState<Bool>.Binding? = nil) {
            self.prompt = prompt
            _text = text
            self.focus = focus
        }

        /// The accessibility identifier every pinned search field has, for UI tests.
        static let identifier = "PinnedSearchField"

        var body: some View {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.secondary)
                    .accessibilityHidden(true)
                field
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier(Self.identifier)
                if !text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(Color.secondary)
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.s)
            .background(DS.Colors.surface, in: .capsule)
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
