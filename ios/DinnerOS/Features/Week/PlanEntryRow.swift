import SwiftUI

/// A planned recipe: thumbnail, name, servings, note, and whether it was cooked or
/// skipped.
struct PlanEntryRow: View {
    let entry: PlanEntry
    var outcome: EventReporter.EntryOutcome?

    @Environment(MenuStore.self) private var menu
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var thumbnailWidth = 64.0

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            if !dynamicTypeSize.isAccessibilitySize {
                RecipeImage(url: entry.recipe.imageURL, title: entry.recipe.name)
                    .frame(width: min(thumbnailWidth, 96))
                    .clipShape(.rect(cornerRadius: DS.Radius.small))
            }
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(entry.recipe.name)
                    .font(.headline)
                HStack(spacing: DS.Space.xs) {
                    Text(MenuFormat.servings(entry.servings))
                    if menu.isAddOn(entry) {
                        AddOnLabel()
                    }
                    if entry.isFromAutopilot {
                        AutopilotEntryBadge()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(DS.Colors.secondaryText)
                if !entry.note.isEmpty {
                    Text(entry.note)
                        .font(.subheadline)
                        .italic()
                        .foregroundStyle(DS.Colors.secondaryText)
                        .lineLimit(3)
                        .accessibilityLabel("Note: \(entry.note)")
                }
                outcomeLabel
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, DS.Space.hairline)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var outcomeLabel: some View {
        switch outcome {
        case .cooked:
            OutcomeLabel(title: String(localized: "Made"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.tint)
        case .skipped(let reason):
            OutcomeLabel(
                title: reason.map { String(localized: "Not made: \($0.title)") } ?? String(localized: "Not made"),
                systemImage: "xmark.circle.fill"
            )
            .foregroundStyle(DS.Colors.secondaryText)
        case nil:
            EmptyView()
        }
    }
}

/// "✓ Made" with the icon right next to its word. A Label in a list row puts its icon in the
/// row's wide icon column, which left a big gap before "Made" on By Day (Hark's build 123 review).
private struct OutcomeLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: DS.Space.xxs) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            Text(title)
        }
        .font(.caption.weight(.semibold))
    }
}

#Preview {
    List(Array(PlanPreviewData.plan.entries.enumerated()), id: \.element.id) { index, entry in
        PlanEntryRow(entry: entry, outcome: index == 0 ? .cooked : index == 1 ? .skipped(.noTime) : nil)
    }
    // The row asks the menu whether an entry is an add-on.
    .menuPreviewEnvironment()
}
