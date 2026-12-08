import SwiftUI

/// "Customize your meal": swap the protein or double it. Choosing an option saves to the
/// planned meal at once; before the meal is added, the choice is kept and applied with it.
struct RecipeCustomizeSection: View {
    let groups: [CustomizationGroup]
    @Binding var selections: [String: String]
    let choose: (CustomizationGroup, CustomizationChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Label("Customize Your Meal", systemImage: "arrow.triangle.swap")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .dsRestText(.lines, font: .title3.weight(.semibold))
                Text("Swap the protein or double it.")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .dsRestText(.lines, font: .subheadline)
            }
            // Fades out whole under the pinned picker, and never rests half faded under it
            // (Hark's review, build 122 round 5).
            .dsFadesAtBarEdge()
            ForEach(groups) { group in
                VStack(spacing: 0) {
                    ForEach(Array(group.choices.enumerated()), id: \.element.id) { index, choice in
                        Button {
                            choose(group, choice)
                        } label: {
                            row(group: group, choice: choice)
                        }
                        .buttonStyle(.plain)
                        if index < group.choices.count - 1 {
                            Divider()
                                .padding(.leading, 60)
                        }
                    }
                }
                .padding(.vertical, DS.Space.xxs)
                .background(DS.Colors.surface, in: .rect(cornerRadius: DS.Radius.large))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Choices for \(group.ingredientName)")
            }
        }
    }

    private func row(group: CustomizationGroup, choice: CustomizationChoice) -> some View {
        let isSelected = selections[group.ingredientKey] == choice.id
        return HStack(spacing: DS.Space.m) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary))
            IngredientPhoto(url: choice.thumbnailURL(in: group), name: choice.label, size: 40)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                // At rest the bottom bar's fade never lies over the name (`DSRestText`). The
                // amount under it may go on into the fade, as an ingredient row's does: hiding it
                // whole took a solid band over the row, cutting "2x Chopped Chicken Breast" on an
                // SE (Hark's build 136 review, item 12).
                Text(choice.label)
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .dsRestText(.lines, font: .headline)
                HStack(spacing: DS.Space.xs) {
                    if !choice.amountText.isEmpty {
                        Text(choice.amountText)
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                    }
                    if let badge = choice.badge {
                        MenuChip(text: badge, isProminent: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.sm)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

#Preview("Customize") {
    ScrollView {
        RecipeCustomizeSection(
            groups: MenuPreviewData.customizations, selections: .constant(["i-pork": "beef"])
        ) { _, _ in }
        .padding(DS.Space.l)
    }
}
