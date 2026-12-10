import SwiftUI

/// A searchable list of IANA time zones.
struct TimeZonePicker: View {
    @Binding var selection: String

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private static let identifiers = TimeZone.knownTimeZoneIdentifiers.sorted()
    /// Worked out once: every keystroke then only compares words.
    private static let index = FuzzySearchIndex(
        identifiers, name: { cityName(for: $0) }, other: { [$0, localizedName(for: $0)] })

    private var results: [String] { Self.results(for: query) }

    /// Time zones matching `query` by city, region, or zone name (`FuzzySearch`: typos, any word
    /// order, so "york new" finds New York), best match first; all of them when blank.
    static func results(for query: String) -> [String] {
        index.search(query)
    }

    var body: some View {
        List(results, id: \.self) { identifier in
            Button {
                selection = identifier
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Text(Self.cityName(for: identifier))
                            .foregroundStyle(.primary)
                        Text("\(Self.localizedName(for: identifier)) · \(identifier)")
                            .font(.caption)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    Spacer()
                    if identifier == selection {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
            }
            .accessibilityAddTraits(identifier == selection ? .isSelected : [])
        }
        .overlay {
            if results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "City or time zone")
        .navigationTitle("Time Zone")
    }

    /// "Denver (Mountain Time)" for "America/Denver".
    static func summary(for identifier: String) -> String {
        "\(cityName(for: identifier)) (\(localizedName(for: identifier)))"
    }

    static func cityName(for identifier: String) -> String {
        identifier.split(separator: "/").last.map { String($0).replacing("_", with: " ") } ?? identifier
    }

    static func localizedName(for identifier: String) -> String {
        TimeZone(identifier: identifier)?.localizedName(for: .generic, locale: .current) ?? identifier
    }
}

#Preview {
    @Previewable @State var selection = "America/Denver"
    NavigationStack {
        TimeZonePicker(selection: $selection)
    }
}
