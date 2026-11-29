import SwiftUI

/// A suggestion on the meal card it goes with, under the servings control: "Add Garlic Bread?",
/// one short line saying why, and Add or Not This Week. It scrolls with its card in the carousel.
///
/// Build 122 listed suggestions in "Goes well with your meals", under Shared Recipes and far from
/// the meal each belonged to (Merrill, Nov 29: "Add Garlic Bread? with Chicken Sausage Spaghetti
/// Bolognese on Monday" sat way down the Menu). The section is kept only for a suggestion whose
/// meal has no card on screen (`MealCardPairing.unplaced`).
///
/// A card shows one suggestion, the first; once it's added or turned down, the next one shows.
/// Every line is one line long, so a neighbour without a suggestion keeps the same room
/// (`Space`) and the week's cards stay one height (`MealCardRows.holdsPairing`).
struct MealCardPairingRow: View {
    let entry: PlanEntry
    let pairing: Pairing

    @Environment(PairingsStore.self) private var pairings
    @Environment(AutopilotStore.self) private var autopilot
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var actionError: String?

    /// For the UI tests: a companion's suggestion and any other add-on's.
    static let companionID = "CompanionSuggestion"
    static let pairingID = "PairingSuggestion"

    var body: some View {
        let isBusy = pairings.isBusy(entryID: entry.id, key: pairing.key)
        MealCardPairingLayout(
            prompt: PairingFormat.addPrompt(pairing),
            reason: PairingFormat.reason(pairing, vocabulary: autopilot.vocabulary),
            isBusy: isBusy,
            add: { perform { try await pairings.accept(entryID: entry.id, key: pairing.key) } },
            notThisWeek: { perform { try await pairings.dismiss(entryID: entry.id, key: pairing.key) } }
        )
        .disabled(isBusy)
        .alert("Couldn’t Change Your Week", isPresented: Binding(presenting: $actionError)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(PairingFormat.addPrompt(pairing)) \(MealCardPairing.withMeal(name: entry.recipe.name, day: entry.day))"
        )
        .accessibilityIdentifier(pairing.isCompanion ? Self.companionID : Self.pairingID)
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

    /// The same room, empty, on a card with no suggestion beside one that has it.
    struct Space: View {
        var body: some View {
            MealCardPairingLayout(
                prompt: "Add Garlic Bread?", reason: "You usually have it with pasta", isBusy: false,
                add: {}, notThisWeek: {}
            )
            .hidden()
            .accessibilityHidden(true)
        }
    }
}

/// The row's look, shared by the row and the room it keeps on other cards.
private struct MealCardPairingLayout: View {
    let prompt: String
    let reason: String?
    let isBusy: Bool
    let add: () -> Void
    let notThisWeek: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// One line each, so every card's row is one height; stacked cards (accessibility sizes)
    /// don't line up, so their text wraps instead.
    private var lineLimit: Int? { dynamicTypeSize.isAccessibilitySize ? nil : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(prompt)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(lineLimit)
                    .minimumScaleFactor(0.85)
                // A line is always kept, so a suggestion without a reason is no shorter.
                Text(reason ?? " ")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(lineLimit)
                    .accessibilityHidden(reason == nil)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.s) { buttons }
                VStack(alignment: .leading, spacing: DS.Space.s) { buttons }
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.08), in: .rect(cornerRadius: DS.Radius.medium))
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Add", action: add)
            .buttonStyle(.dsPrimary(.small))
        Button("Not This Week", action: notThisWeek)
            .buttonStyle(.dsSecondary(.small))
        if isBusy {
            ProgressView()
                .controlSize(.small)
        }
    }
}

/// Which suggestion goes on which card, worked out from the plan and the week's pairings alone.
enum MealCardPairing {
    /// The suggestion a meal's card shows: the first one offered with it.
    static func shown(_ suggestions: [Pairing]) -> Pairing? {
        suggestions.first
    }

    /// Suggestions whose meal has no card on the Menu (its plan entry isn't among the cards
    /// shown), for "Goes well with your meals". Usually none.
    static func unplaced<Meal>(
        _ suggestions: [(meal: Meal, pairing: Pairing)], entryID: (Meal) -> String, cardEntryIDs: Set<String>
    ) -> [(meal: Meal, pairing: Pairing)] {
        suggestions.filter { !cardEntryIDs.contains(entryID($0.meal)) }
    }

    /// "with Chicken Noodle Soup on Thursday", or without the day when it's unscheduled.
    static func withMeal(name: String, day: PlanDay?) -> String {
        guard let day else { return String(localized: "with \(name)") }
        return String(localized: "with \(name) on \(day.name())")
    }
}
