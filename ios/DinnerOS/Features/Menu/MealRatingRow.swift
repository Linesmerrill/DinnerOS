import SwiftUI

/// Five stars under every planned meal's title: one tap rates it. "How was it?" once its night
/// has passed or it's marked made; on a meal still ahead, how you rated it last time (Merrill,
/// Nov 23: build 121 had limited the stars to past and made meals).
///
/// The rating screen is at the bottom of a recipe's Description tab, which is a photo, a title
/// block and a scroll away from the meal itself, and nothing on the Menu ever mentions it. This is
/// the same rating, on the card the meal is already showing on, so the answer costs one tap at the
/// moment the question makes sense.
///
/// A tap saves the score alone. An existing comment and tags are carried through untouched, so
/// changing a 4 to a 5 here never quietly discards what someone typed on the recipe screen, and
/// the fuller rating — tags, a comment, removing it — stays there.
struct MealRatingRow: View {
    /// The card's recipe, which carries the member's own rating and the household average.
    let recipe: RecipeSummary
    /// Another card in the row is rated and shows its follow-up button (`MealCardRows`), so an
    /// unrated row keeps that line too.
    var holdsFollowUp = false
    /// The meal has been had (its night is over, or it's marked made), so an unrated row asks.
    var asks = true

    @Environment(RecipeLibrary.self) private var library
    @Environment(MenuStore.self) private var menu

    @State private var isSaving = false
    @State private var failed = false
    @State private var savedCount = 0
    /// Asks what could have been better after a rating under five; a five asks only when tapped.
    @State private var asksWhy = false

    private var score: Int { recipe.myRating?.score ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            HStack(spacing: DS.Space.s) {
                Text(Self.title(score: score, asks: asks))
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            StarRatingControl(score: binding)
                .disabled(isSaving)
            // The answers can be given or changed any time, a five included: a meal that was
            // great can still have had too few noodles, and that shouldn't cost it a star.
            if (1...5).contains(score) {
                Button(followUpTitle) {
                    asksWhy = true
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .padding(.top, DS.Space.hairline)
            } else if holdsFollowUp {
                // A rated neighbour shows its follow-up button: keep its line so the cards match.
                Self.followUpSpace
            }
            if failed {
                Text("Couldn’t save that rating. Tap a star to try again.")
                    .font(.caption)
                    .foregroundStyle(DS.Colors.errorText)
            }
        }
        .sensoryFeedback(.success, trigger: savedCount)
        .dsSheet(isPresented: $asksWhy) {
            RatingFeedbackSheet(
                recipeID: recipe.id, recipeName: recipe.name, score: score, rating: recipe.myRating)
        }
    }

    /// The line over the stars: what you gave it, else the question once the meal's been had,
    /// else that it has no rating yet.
    nonisolated static func title(score: Int, asks: Bool) -> String {
        if score > 0 { return String(localized: "Your rating") }
        return asks ? String(localized: "How was it?") : RatingFormat.unrated
    }

    private var followUpTitle: LocalizedStringKey {
        let answered = recipe.myRating?.misses?.isEmpty == false || hasFollowUpTags
        switch (score == 5, answered) {
        case (true, true): return "Edit What You’d Change"
        case (true, false): return "Anything to Change?"
        case (false, true): return "Edit What Could Be Better"
        case (false, false): return "What Could Be Better?"
        }
    }

    /// Whether the saved rating already has answers from the follow-up questions.
    private var hasFollowUpTags: Bool {
        let followUp: Set<RatingTag> = [
            .tooSalty, .tooSweet, .tooSpicy, .tooBland, .tooDry, .tooSoggy, .tookTooLong, .tooMuchWork,
            .portionTooSmall, .portionTooBig,
        ]
        return recipe.myRating?.tags.contains(where: followUp.contains) == true
    }

    /// Reads the saved score and saves on a tap. `StarRatingControl` is the recipe screen's own
    /// control, so the stars, the hit targets, and what VoiceOver says are the same in both places.
    private var binding: Binding<Int> {
        Binding(get: { score }, set: { save($0) })
    }

    private func save(_ value: Int) {
        guard RatingLimits.scores.contains(value), value != score, !isSaving else { return }
        isSaving = true
        failed = false
        Task {
            defer { isSaving = false }
            do {
                var draft = RatingDraft(rating: recipe.myRating)
                draft.score = value
                let saved = try await library.saveRating(draft, recipeID: recipe.id)
                // The library reloads the rated recipe, so its cached copy carries the new
                // household average; without one the card keeps the average it had.
                menu.applyRating(
                    recipeID: recipe.id, mine: saved,
                    household: library.cachedRecipe(id: recipe.id)?.householdRating)
                savedCount += 1
                // Under five: ask what could have been better, once, right away.
                if value < 5 { asksWhy = true }
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
        }
    }
}

extension MealRatingRow {
    /// The row's height with nothing in it: "How was it?" and the stars, hidden, for a card that
    /// doesn't ask yet beside one that does, and the follow-up button's line when a neighbour
    /// shows one.
    struct Space: View {
        var holdsFollowUp = false

        var body: some View {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text("How was it?")
                    .font(.subheadline)
                StarRatingControl(score: .constant(0))
                if holdsFollowUp {
                    MealRatingRow.followUpSpace
                }
            }
            .hidden()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The follow-up button's line, hidden: the longest of its titles, in its font and padding.
    static var followUpSpace: some View {
        Text("Edit What Could Be Better")
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.top, DS.Space.hairline)
            .hidden()
            .accessibilityHidden(true)
    }
}

#Preview("Unrated") {
    MealRatingRow(recipe: MenuPreviewData.cards[1].recipe)
        .padding(DS.Space.l)
        .menuPreviewEnvironment()
}

#Preview("Rated") {
    MealRatingRow(recipe: RecipePreviewData.summaries[0])
        .padding(DS.Space.l)
        .menuPreviewEnvironment()
}
