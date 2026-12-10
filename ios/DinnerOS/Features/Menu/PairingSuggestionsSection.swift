import SwiftUI

/// "Goes well with your meals": only the suggestions whose meal has no card on the Menu, one
/// quiet row each, with Add and Not This Week.
///
/// A suggestion shows on its meal's card (`MealCardPairingRow`): here, under Shared Recipes, it
/// sat far from the meal it went with (Merrill, Nov 29). This section is what's left for one
/// whose meal isn't among the cards, and hides itself otherwise, so most weeks never show it.
struct PairingSuggestionsSection: View {
    @Environment(PairingsStore.self) private var pairings
    @Environment(PlanStore.self) private var plans
    @Environment(MenuStore.self) private var menu
    @Environment(HouseholdStore.self) private var households
    @Environment(AutopilotStore.self) private var autopilot

    @State private var actionError: String?

    /// Hiding controls is a convenience; the API enforces `plan.edit`.
    private var canEdit: Bool {
        households.access?.can(.planEdit) == true && plans.isDraft && menu.selectedTiming != .past
            && !pairings.isForbidden
    }

    /// The plan entries Your Meals shows as cards; none until the plan has loaded.
    private var cardEntryIDs: Set<String> {
        guard plans.phase == .loaded else { return [] }
        return Set(plans.plan?.entries.map(\.id) ?? [])
    }

    private var suggestions: [(meal: MealPairings, pairing: Pairing)] {
        MealCardPairing.unplaced(pairings.openSuggestions, entryID: \.entryID, cardEntryIDs: cardEntryIDs)
    }

    var body: some View {
        if canEdit, !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                MenuSectionHeader(
                    title: String(localized: "Goes well with your meals"),
                    subtitle: String(localized: "Sides and extras for this week’s dinners")
                )
                .padding(.horizontal, DS.Space.l)
                VStack(spacing: 0) {
                    ForEach(Array(suggestions.enumerated()), id: \.offset) { index, item in
                        row(meal: item.meal, pairing: item.pairing)
                        if index < suggestions.count - 1 {
                            Divider()
                                .padding(.leading, DS.Space.l)
                        }
                    }
                }
                .background(DS.Colors.surface, in: .rect(cornerRadius: DS.Radius.large))
                .padding(.horizontal, DS.Space.l)
            }
            .alert("Couldn’t Change Your Week", isPresented: Binding(presenting: $actionError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func row(meal: MealPairings, pairing: Pairing) -> some View {
        let isBusy = pairings.isBusy(entryID: meal.entryID, key: pairing.key)
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(PairingFormat.addPrompt(pairing))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Text(withMeal(meal))
                    .font(.caption)
                    .foregroundStyle(DS.Colors.secondaryText)
                if let reason = PairingFormat.reason(pairing, vocabulary: autopilot.vocabulary) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: DS.Space.m) {
                Button("Add") {
                    perform { try await pairings.accept(entryID: meal.entryID, key: pairing.key) }
                }
                .buttonStyle(.dsPrimary(.small))
                Button("Not This Week") {
                    perform { try await pairings.dismiss(entryID: meal.entryID, key: pairing.key) }
                }
                .buttonStyle(.dsSecondary(.small))
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
            .disabled(isBusy)
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(PairingFormat.addPrompt(pairing)) \(withMeal(meal))")
        .accessibilityIdentifier(pairing.isCompanion ? "CompanionSuggestion" : "PairingSuggestion")
    }

    /// "with Chicken Noodle Soup on Thursday", or without the day when it's unscheduled.
    private func withMeal(_ meal: MealPairings) -> String {
        MealCardPairing.withMeal(name: meal.recipe.name, day: meal.day)
    }

    private func perform(_ change: @escaping () async throws -> Void) {
        Task {
            do {
                try await change()
            } catch is CancellationError {
                return
            } catch {
                actionError = HouseholdStore.message(for: error)
            }
        }
    }
}

#Preview("Suggestions") {
    NavigationStack {
        ScrollView {
            PairingSuggestionsSection()
                .padding(.vertical)
        }
    }
    .menuPreviewEnvironment(pairings: MenuPreviewData.weekPairings)
}
