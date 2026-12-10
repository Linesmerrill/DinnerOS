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
/// A neighbour without one keeps no room for it: held room left an empty band under its servings
/// control (Hark, build 123, the iPad upright), so that card simply ends at its last row.
///
/// On a wide card (the iPad's grid) it sits beside the servings control instead, passed in as
/// `beside`: "Add Caesar Salad Kit?" over small Add and Not This Week buttons, and the reason
/// on one line under both. The card grows by about that line, not by a whole box, so its
/// neighbour shows no empty band under its own servings control (Hark's build 123 review,
/// round 11: the box made the card 110 points taller).
struct MealCardPairingRow<Beside: View>: View {
    let entry: PlanEntry
    let pairing: Pairing
    /// The servings control to sit beside, on a wide card; nil keeps the row under it.
    let beside: Beside?

    init(entry: PlanEntry, pairing: Pairing, beside: Beside) {
        self.entry = entry
        self.pairing = pairing
        self.beside = beside
    }

    @Environment(PairingsStore.self) private var pairings
    @Environment(AutopilotStore.self) private var autopilot
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var actionError: String?

    /// For the UI tests: a companion's suggestion and any other add-on's.
    static var companionID: String { MealCardPairingIDs.companion }
    static var pairingID: String { MealCardPairingIDs.pairing }

    var body: some View {
        let isBusy = pairings.isBusy(entryID: entry.id, key: pairing.key)
        let add = { perform { try await pairings.accept(entryID: entry.id, key: pairing.key) } }
        let notThisWeek = { perform { try await pairings.dismiss(entryID: entry.id, key: pairing.key) } }
        Group {
            if let beside {
                MealCardPairingBesideLayout(
                    beside: beside, prompt: PairingFormat.shortAddPrompt(pairing),
                    reason: reason,
                    isBusy: isBusy, add: add, notThisWeek: notThisWeek,
                    label: accessibilityLabel, identifier: identifier
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(MealCardPairingIDs.servingsWithSuggestion)
            } else {
                MealCardPairingLayout(
                    prompt: PairingFormat.addPrompt(pairing),
                    reason: reason,
                    isBusy: isBusy, add: add, notThisWeek: notThisWeek
                )
                .modifier(SuggestionElement(label: accessibilityLabel, identifier: identifier))
            }
        }
        .disabled(isBusy)
        .alert("Couldn’t Change Your Week", isPresented: Binding(presenting: $actionError)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    /// Why it's suggested, unless that only names this card's own meal.
    private var reason: String? {
        MealCardPairing.reason(
            PairingFormat.reason(pairing, vocabulary: autopilot.vocabulary), onCardOf: entry.recipe.name)
    }

    private var accessibilityLabel: String {
        "\(PairingFormat.addPrompt(pairing)) \(MealCardPairing.withMeal(name: entry.recipe.name, day: entry.day))"
    }

    private var identifier: String { pairing.isCompanion ? Self.companionID : Self.pairingID }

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

extension MealCardPairingRow where Beside == EmptyView {
    /// The row under the servings control.
    init(entry: PlanEntry, pairing: Pairing) {
        self.entry = entry
        self.pairing = pairing
        self.beside = nil
    }
}

/// For the UI tests: a companion's suggestion and any other add-on's, and on a wide card the
/// servings control with the suggestion beside it.
enum MealCardPairingIDs {
    static let companion = "CompanionSuggestion"
    static let pairing = "PairingSuggestion"
    static let servingsWithSuggestion = "menu.servingsWithSuggestion"
}

/// The suggestion as one element VoiceOver reads by its question and meal.
private struct SuggestionElement: ViewModifier {
    let label: String
    let identifier: String

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
    }
}

/// Which way a card lays its suggestion out (`MealCardPairingRow`).
enum MealCardSuggestionPlacement: Equatable {
    /// Under the servings control, in a box of its own: phones and the Duo.
    case below
    /// Beside the servings control: a wide card, where the box would make the card far taller
    /// than its neighbours.
    case beside

    /// iPad grid cards (a regular-width screen) and any card at least `wideCard` points across
    /// put it beside; text larger than the default size keeps it below, where it has the
    /// card's whole width. Beside, an iPad card (352 points) has about 10 points to spare.
    static func of(cardWidth: CGFloat, regularWidth: Bool, largeText: Bool) -> Self {
        guard !largeText, cardWidth > 0 else { return .below }
        return regularWidth || cardWidth >= wideCard ? .beside : .below
    }

    static let wideCard: CGFloat = 480
}

/// The suggestion beside the servings control: the question over Add and Not This Week, and
/// the reason on one line under both. Two lines of text at most.
private struct MealCardPairingBesideLayout<Beside: View>: View {
    let beside: Beside
    let prompt: String
    let reason: String?
    let isBusy: Bool
    let add: () -> Void
    let notThisWeek: () -> Void
    /// The question and its buttons are one element, read by this label.
    let label: String
    let identifier: String

    private static var buttonFont: Font { .caption.weight(.semibold) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            // Top-aligned, so the servings control sits level with the neighbouring card's: centered
            // on the question and its buttons it sat a few points lower (Hark's build 124 review).
            HStack(alignment: .top, spacing: DS.Space.s) {
                beside
                VStack(alignment: .leading, spacing: 0) {
                    // A long name shrinks a little, then ends in "…": the full question is the
                    // element's label.
                    Text(prompt)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    HStack(spacing: DS.Space.xxs) {
                        Button("Add", action: add)
                            .buttonStyle(.dsPrimary(.small, font: Self.buttonFont))
                        Button("Not This Week", action: notThisWeek)
                            .buttonStyle(.dsSecondary(.small, font: Self.buttonFont))
                        if isBusy {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .modifier(SuggestionElement(label: label, identifier: identifier))
            }
            if let reason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
    }
}

/// The row's look.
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
                    .foregroundStyle(DS.Colors.secondaryText)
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
        // The standard card surface: a faint tint was nearly the page's color in dark mode (Hark).
        .background(DS.Colors.surface, in: .rect(cornerRadius: DS.Radius.medium))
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
    /// The suggestion a meal's card shows: the first one offered with it that isn't the meal
    /// itself (a meal is never suggested with itself, Hark's build 124 review).
    static func shown(_ suggestions: [Pairing], mealName: String? = nil) -> Pairing? {
        guard let mealName, !mealName.isEmpty else { return suggestions.first }
        return suggestions.first {
            $0.name.compare(mealName, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        }
    }

    /// Suggestions whose meal has no card on the Menu (its plan entry isn't among the cards
    /// shown), for "Goes well with your meals". Usually none.
    static func unplaced<Meal>(
        _ suggestions: [(meal: Meal, pairing: Pairing)], entryID: (Meal) -> String, cardEntryIDs: Set<String>
    ) -> [(meal: Meal, pairing: Pairing)] {
        suggestions.filter { !cardEntryIDs.contains(entryID($0.meal)) }
    }

    /// The reason a card shows under its suggestion. "Goes with Chicken Penne al Limone" on
    /// Chicken Penne al Limone's own card says the meal goes with itself, so it's left off
    /// there: the card already says which meal it's for (Hark's build 124 review).
    static func reason(_ reason: String?, onCardOf mealName: String) -> String? {
        guard let reason, !reason.isEmpty else { return nil }
        let name = mealName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return reason }
        let own = String(localized: "Goes with \(name)")
        return reason.compare(own, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            ? nil : reason
    }

    /// "with Chicken Noodle Soup on Thursday", or without the day when it's unscheduled.
    static func withMeal(name: String, day: PlanDay?) -> String {
        guard let day else { return String(localized: "with \(name)") }
        return String(localized: "with \(name) on \(day.name())")
    }
}
