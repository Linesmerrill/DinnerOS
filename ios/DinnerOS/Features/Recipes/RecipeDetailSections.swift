import SwiftUI

// MARK: - Customization

/// Swap or double the protein, then the add-ons that go with the meal. The two belong
/// together: both change what arrives with this meal, and neither is reading material.
struct RecipeCustomizationSection: View {
    let customizations: [CustomizationGroup]
    @Binding var selections: [String: String]
    let choose: (CustomizationGroup, CustomizationChoice) -> Void
    let pairings: RecipePairings
    /// The recipe as a summary, for planning it when a pairing is added before it is.
    let summary: RecipeSummary
    let reloadPairings: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if !customizations.isEmpty {
                RecipeCustomizeSection(groups: customizations, selections: $selections, choose: choose)
            }
            RecipePairingsSection(pairings: pairings, recipe: summary, reload: reloadPairings)
        }
    }
}

// MARK: - Notes for next time

/// What the member wrote for next time when rating it ("Ramen Noodles: Get lo mein noodles"),
/// under the title, so it's seen when the meal is planned again.
struct RecipeNotesForNextTime: View {
    let notes: [RatingMiss]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Label("Your Notes for Next Time", systemImage: "note.text")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.Colors.warningText)
                .accessibilityAddTraits(.isHeader)
            ForEach(notes, id: \.self) { note in
                (Text(note.name).fontWeight(.semibold) + Text(": ") + Text(note.note))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: DS.Radius.medium))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Description

/// What the meal is, what it's cooked with, how the household rated it, and when it was last
/// ordered: everything about the recipe that is read rather than changed.
struct RecipeDescriptionSection: View {
    let recipe: Recipe
    /// Whether the meal has been cooked: only then does it ask for a rating
    /// (`RecipeRatingVisibility`).
    var hasBeenCooked = false

    @Environment(HouseholdStore.self) private var households

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if let description = recipe.description, !description.isEmpty {
                Text(description)
                    .foregroundStyle(DS.Colors.secondaryText)
                    // Each line rests whole above the bottom bar's fade or under the bar
                    // (`DSRestText`; Hark's build 123 review, round 12).
                    .dsRestText(.lines, font: .body)
                    .dsFadesAtBarEdge()
            }
            if !recipe.utensils.isEmpty {
                DetailSection("Utensils") {
                    Text(recipe.utensils.formatted(.list(type: .and)))
                        .foregroundStyle(DS.Colors.secondaryText)
                        .dsRestText(.lines, font: .body)
                }
                .dsFadesAtBarEdge()
            }
            // After the meal itself, where someone who just cooked it finishes reading.
            if hasBeenCooked {
                RecipeRatingSection(recipe: recipe) { _ in }
            }
            RecipeAutopilotSection(recipeID: recipe.id)
            DetailSection("Order History") {
                if recipe.orderWeeks.isEmpty {
                    Text("Not ordered yet")
                        .foregroundStyle(DS.Colors.secondaryText)
                        .dsRestText(.lines, font: .body)
                } else {
                    Text(RecipeFormat.timesOrdered(recipe.timesOrdered))
                        .foregroundStyle(DS.Colors.secondaryText)
                        .dsRestText(.lines, font: .body)
                    ForEach(recipe.orderWeeks.reversed().prefix(6), id: \.self) { week in
                        Text(ISOWeek(week)?.weekOf(weekStartsOn: households.weekStartsOn) ?? week)
                            .dsRestText(.lines, font: .body)
                    }
                }
            }
        }
    }
}

// MARK: - Ingredients

/// Allergens, the serving size, and the ingredient list with round photos. An ingredient the
/// household leaves out stays on the list, struck through, with a way to put it back; a
/// component (a crema made from store ingredients) shows what it's made of.
struct RecipeIngredientsSection: View {
    @Environment(SpecialtyStore.self) private var specialties
    let recipe: Recipe
    @Binding var servings: Int?
    /// The serving size as a picker; off when the bottom bar already has the stepper, so the
    /// size is named here but changed in one place.
    var showsServingPicker = true
    /// The rendered steps, which carry each ingredient's left-out state. `nil` until they load.
    var instructions: RecipeInstructions? = nil
    /// Whether this member may leave ingredients out (`plan.edit`). Others see the state only.
    var canEdit = false
    /// Whether the recipe is planned this week, so it can be skipped just this once.
    var canSkipOnce = false
    /// Ingredients with a change in flight, by line ID.
    var working: Set<String> = []
    var leaveOut: (RecipeIngredientState, IngredientLeaveOut) -> Void = { _, _ in }
    var putBack: (RecipeIngredientState) -> Void = { _ in }
    /// Where each row and its name sit in the coordinate space `peekSpace` (the page's content),
    /// for the bottom bar's fade (`IngredientPeek`): the row's ID with its frame and its name's
    /// bottom, or `nil` when the row goes away.
    var peekSpace: String? = nil
    var reportRow: (String, IngredientPeek.Row?) -> Void = { _, _ in }
    /// The space between rows and above the list (`IngredientPeek.rowGap`, `listGap`), and where
    /// the serving size ends in `peekSpace`, for the page to set them.
    var rowGap: CGFloat = IngredientPeek.usualRowGap
    /// The space after each row, where it differs around a taller row (`IngredientPeek.gaps`).
    var rowGaps: [CGFloat] = []
    var listGap: CGFloat = IngredientPeek.usualListGap
    /// Room above the allergens, for a list gap past `IngredientPeek.maxListGap`.
    var headerPad: CGFloat = 0
    /// Reported without `headerPad`, so the spacing never chases its own change.
    var reportHeaderBottom: (CGFloat) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Each row's frame and its name's bottom, in `peekSpace`, until both are known.
    @State private var rowFrames: [String: CGRect] = [:]
    @State private var nameBottoms: [String: CGFloat] = [:]

    private var options: [Int] { recipe.servingOptions }

    private func report(_ id: String) {
        guard let frame = rowFrames[id], let nameBottom = nameBottoms[id] else { return }
        reportRow(id, IngredientPeek.Row(top: frame.minY, nameBottom: nameBottom, bottom: frame.maxY))
    }

    var body: some View {
        let lines = recipe.ingredientLines(servings: servings ?? options.first ?? 0)
        let states = RecipeIngredientStates.make(lines: lines, instructions: instructions)
        VStack(alignment: .leading, spacing: 0) {
            header(count: states.count)
            // Every row the same height, imported or typed (Hark's build 123 review, round 11);
            // the page spaces them so the bottom bar's edge falls on a row's amount
            // (`IngredientPeek`, round 12).
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                    // Each row fades out whole under the pinned picker, never cut in half.
                    IngredientRow(
                        line: state.line, state: state, canEdit: canEdit && state.canLeaveOut,
                        canSkipOnce: canSkipOnce, isWorking: working.contains(state.id),
                        leaveOut: { leaveOut(state, $0) }, putBack: { putBack(state) },
                        frameSpace: peekSpace,
                        onNameBottom: { bottom in
                            guard nameBottoms[state.id] != bottom else { return }
                            nameBottoms[state.id] = bottom
                            report(state.id)
                        },
                        specialty: canEdit
                            ? SpecialtyBuyOrMake.specialty(named: state.line.name, in: specialties.items) : nil,
                        buyOrMake: { make in buyOrMake(state.line.name, make: make) }
                    )
                    .dsFadesAtBarEdge()
                    .qaMarker(QAMarkers.ingredientRow, label: state.line.name, isShown: true, behind: true)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        peekSpace.map { proxy.frame(in: .named($0)) } ?? .zero
                    } action: { frame in
                        guard peekSpace != nil, rowFrames[state.id] != frame else { return }
                        rowFrames[state.id] = frame
                        report(state.id)
                    }
                    .onDisappear {
                        rowFrames[state.id] = nil
                        nameBottoms[state.id] = nil
                        reportRow(state.id, nil)
                    }
                    .padding(.top, index == 0 ? 0 : (index - 1 < rowGaps.count ? rowGaps[index - 1] : rowGap))
                }
            }
            .padding(.top, listGap)
        }
    }

    /// Saves Buy or Make for one sauce; the grocery list follows on its next load.
    private func buyOrMake(_ name: String, make: Bool) {
        guard let item = SpecialtyBuyOrMake.specialty(named: name, in: specialties.items) else { return }
        let optionID = make ? SpecialtyBuyOrMake.makeOptionID(item) : SpecialtyChoice.asIsOptionID
        guard let optionID else { return }
        Task { try? await specialties.choose(optionID: optionID, forSpecialtyWithID: item.id) }
    }

    /// The allergens and the serving size above the list.
    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xl) {
            if !recipe.allergens.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text("Allergens")
                        .font(.subheadline.weight(.semibold))
                    Text(recipe.allergens.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .dsRestText(.whole)
                .dsFadesAtBarEdge()
            }
            servingPicker(count: count)
                .dsFadesAtBarEdge()
        }
        .padding(.top, headerPad)
        .onGeometryChange(for: CGFloat.self) { [headerPad] proxy in
            peekSpace.map { proxy.frame(in: .named($0)).maxY - headerPad } ?? 0
        } action: { bottom in
            if peekSpace != nil { reportHeaderBottom(bottom) }
        }
    }

    /// "Serves 2", with the picker under it where there's one here, and how many ingredients
    /// there are beside it ("17 items"), as the shared recipe page says it (Hark's build 123
    /// review, round 11).
    @ViewBuilder
    private func servingPicker(count: Int) -> some View {
        if showsServingPicker, options.count > 1, let selected = servings {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                servingsHeading(selected, count: count)
                let selection = Binding(get: { selected }, set: { servings = $0 })
                if dynamicTypeSize.isAccessibilitySize || options.count > 4 {
                    Picker("Servings", selection: selection) {
                        ForEach(options, id: \.self) { option in
                            Text(MenuFormat.servings(option)).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    Picker("Servings", selection: selection) {
                        ForEach(options, id: \.self) { option in
                            Text("\(option)").tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        } else if let shown = servings ?? options.first {
            servingsHeading(shown, count: count)
        }
    }

    private func servingsHeading(_ servings: Int, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(MenuFormat.servings(servings).capitalized)
                .font(.headline)
            Spacer(minLength: DS.Space.s)
            if count > 0 {
                Text(CatalogRecipeHeader.ingredientCount(count))
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.quietText)
                    .accessibilityIdentifier("recipeIngredients.count")
            }
        }
        .dsRestText(.whole)
    }
}

/// The ingredient list against the bottom bar's fade, wherever the list rests: every row above
/// the cut one reads whole, name and amount; the cut row's name reads whole above the fade and
/// the bar's edge crosses the rest of it, its amount and photo, so it plainly goes on; and nothing
/// of the row after it shows. The recipe pages showed a whole-looking row with its amount ghosted,
/// then a sliver of the next photo with no name, so the list looked finished; on the iPad in
/// portrait, where the bar crossed a row's amount, it read right (Hark's build 123 review,
/// round 12, item 1).
///
/// The fade starts just under the cut row's name (`fit`). Where the bar itself starts lower than
/// a few points above that row's bottom, the fade turns solid there instead, the bar's color down
/// to the bar, and that much counts as the bar. The recipe page also spaces its rows (`rowGap`)
/// and its list (`listGap`) so its stops need little or no solid part, and moves a stop to a row
/// where none is needed (`restShift`).
nonisolated enum IngredientPeek {
    /// A row in one coordinate space down the screen: its top, its name's bottom, its bottom.
    struct Row: Equatable, Sendable {
        var top: CGFloat
        var nameBottom: CGFloat
        var bottom: CGFloat

        func moved(by distance: CGFloat) -> Row {
            Row(top: top + distance, nameBottom: nameBottom + distance, bottom: bottom + distance)
        }
    }

    /// The bottom bar's fade at one stop, in the rows' space: where it starts, where it turns
    /// solid (the bar's color from there down), and where the bar starts.
    struct Fit: Equatable, Sendable {
        var fadeTop: CGFloat
        var solidFrom: CGFloat
        var barTop: CGFloat

        /// The whole fade, solid part included, from its top to the bar.
        var height: CGFloat { barTop - fadeTop }
        /// How much of it, nearest the bar, is solid.
        var solid: CGFloat { max(barTop - solidFrom, 0) }
        /// No solid part: the bar's edge itself crosses the cut row (or nothing needs hiding).
        var isClean: Bool { solid < 0.5 }

        /// The usual fade, over a bar starting at `barTop`.
        static func usual(barTop: CGFloat) -> Fit {
            Fit(fadeTop: barTop - IngredientPeek.usualFade, solidFrom: barTop, barTop: barTop)
        }
    }

    /// The fade's usual height, kept where the list isn't against the bar.
    static let usualFade: CGFloat = DS.Size.edgeFade
    /// The shortest the fade gets, so what passes into the bar still fades rather than being cut.
    static let shortestFade: CGFloat = 8
    /// How far under the cut row's name the fade starts.
    static let nameClear: CGFloat = 1
    /// How far above the cut row's bottom the bar's edge (or the fade's solid part) starts at
    /// the lowest, so it plainly crosses the row.
    static let cutBite: CGFloat = 2
    /// How much of a first row's top may lie under the usual fade's last points and not show.
    static let hiddenUnder: CGFloat = 4
    /// The tallest the fade gets (the usual one, or a cut row's name to the next row's name, and
    /// some): the room a page keeps at its end so its last line comes out of it whole.
    static let tallestFade: CGFloat = 76

    /// The fade for rows resting where `rows` are, over a bar starting at `barTop`:
    /// - The list ended above the usual fade, or a last row with room under it: the usual fade,
    ///   or one starting under that row.
    /// - Otherwise the cut row is the lowest whose name fits above the shortest fade, and the
    ///   fade starts just under its name. Where the bar starts lower than `cutBite` above that
    ///   row's bottom, the fade is solid from there, so the edge still crosses the row and
    ///   nothing under it shows.
    /// - A list that hasn't reached the bar's fade yet keeps the usual fade, solid under a first
    ///   row that would show only its top.
    static func fit(_ rows: [Row], barTop: CGFloat) -> Fit {
        let usual = Fit.usual(barTop: barTop)
        let sorted = rows.sorted { $0.top < $1.top }
        guard let first = sorted.first else { return usual }
        if sorted.allSatisfy({ $0.bottom <= barTop - usualFade + 0.5 }) { return usual }
        guard let index = sorted.lastIndex(where: { $0.nameBottom + nameClear + shortestFade <= barTop + 0.01 })
        else {
            guard first.top < barTop - hiddenUnder else { return usual }
            let solidFrom = max(first.top + hiddenUnder, barTop - usualFade + shortestFade)
            return Fit(fadeTop: usual.fadeTop, solidFrom: min(solidFrom, barTop), barTop: barTop)
        }
        let cut = sorted[index]
        if index + 1 == sorted.count, cut.bottom + shortestFade <= barTop + 0.01 {
            // The list's last row, with room under it: whole above the fade.
            return Fit(fadeTop: max(cut.bottom, barTop - usualFade), solidFrom: barTop, barTop: barTop)
        }
        let fadeTop = cut.nameBottom + nameClear
        let solidFrom = max(cut.bottom - cutBite, fadeTop + shortestFade)
        return Fit(fadeTop: fadeTop, solidFrom: min(solidFrom, barTop), barTop: barTop)
    }

    /// `fit` with the fade kept clear of a line of text above the list (the recipe's time and
    /// cuisine under its name), ending at `lineBottom`, where the fade can start under it and
    /// still be the shortest fade: on a small phone at rest that line sat in the usual fade,
    /// all but gone in dark mode (Hark's build 123 review, round 12, item 2).
    static func clearing(_ fit: Fit, lineBottom: CGFloat?) -> Fit {
        guard let lineBottom, lineBottom > fit.fadeTop,
            lineBottom + nameClear + shortestLineFade <= fit.solidFrom + 0.01
        else { return fit }
        var cleared = fit
        cleared.fadeTop = lineBottom + nameClear
        return cleared
    }

    /// `fit` with its ramp moved off the page's other text (`blocks`, in the rows' space), so at
    /// rest a line is whole above the fade or hidden under its solid part (`DSRestText.sparing`).
    /// Never hiding more than `DSRestText.maxSolid` above the bar.
    static func sparing(_ fit: Fit, blocks: [DSRestText.Block]) -> Fit {
        let spared = DSRestText.sparing(
            fadeTop: fit.fadeTop, solidFrom: fit.solidFrom, blocks: blocks,
            highestSolid: fit.barTop - DSRestText.maxSolid)
        guard fit.barTop - spared.solidFrom <= DSRestText.maxSolid else { return fit }
        return Fit(fadeTop: spared.fadeTop, solidFrom: spared.solidFrom, barTop: fit.barTop)
    }

    /// Of the bottoms of lines of text (`lines`, in the rows' space), the lowest that `fit`'s
    /// fade covers and can start under (`clearing`).
    static func lineToClear(_ lines: [CGFloat], in fit: Fit) -> CGFloat? {
        lines.filter { $0 > fit.fadeTop && $0 + nameClear + shortestLineFade <= fit.solidFrom + 0.01 }.max()
    }

    /// The shortest fade under such a line: what follows it is the room above the tabs or the
    /// description, so a short fade there cuts nothing (on an SE the cuisine ended 9 points
    /// above Pick a Day).
    static let shortestLineFade: CGFloat = 4

    /// How far to move a list that rests with `rows` where its fade needs a solid part
    /// (`fit`), so that it doesn't: to the nearest place where a row's top lies on `restLine`
    /// (where a row rests whole under a pinned bar), within `allowed`. Positive moves the content
    /// up. 0 when `current` is true and it's fine where it is; `nil` when no place within
    /// `allowed` works. `stops` are other places the page may rest (the picker's pin, where the
    /// tab opens): a Duo page let go a little past the pin, with a tall row cut by the bar, had
    /// no row stop within `maxShift` and rested with a 64-point blank band over the bar, though
    /// the pin 60 points back was clean (build 135 matrix).
    static func restShift(
        _ rows: [Row], barTop: CGFloat, restLine: CGFloat, allowed: ClosedRange<CGFloat>, current: Bool = true,
        maxShift: CGFloat = .infinity, stops: [CGFloat] = []
    ) -> CGFloat? {
        var shifts: [CGFloat] = current ? [0] : []
        shifts += rows.map { $0.top - restLine }
        shifts += stops
        let near =
            shifts
            .filter { allowed.contains($0) && abs($0) <= maxShift }
            .sorted { abs($0) < abs($1) }
        func solid(_ shift: CGFloat) -> CGFloat { fit(rows.map { $0.moved(by: -shift) }, barTop: barTop).solid }
        if let clean = near.first(where: { solid($0) < 0.5 }) { return clean }
        // None clean (a name on two lines puts the rows after it out of step with the bar): the
        // nearest stop with the least solid part, where that's plainly less than here, so the
        // blank band over the bar stays short ("Shawarma Seasoning Blend" on an SE).
        guard let least = near.min(by: { solid($0) < solid($1) - 0.5 }), solid(least) < solid(0) - leastSolidGain
        else { return nil }
        return least
    }

    /// How much less solid a stop that still needs some must have to be worth moving to.
    static let leastSolidGain: CGFloat = 4

    /// The farthest a stop moves to one where the fade needs no solid part: about a row either
    /// way. Further, a drag ended rows away from where it was let go (the Duo skipped Lemon and
    /// Olive Oil); where no such stop is that near, the page stays and the fade's solid part
    /// does the work.
    static let maxRestShift: CGFloat = 72

    /// How far to move a freely scrolling list (a shared recipe's page) that came to rest with
    /// `rows` where its fade needs a solid part, or with one of `blocks` cut by the top bar's
    /// edge (the Ingredients heading half under an iPad's title, Hark's build 123 review, round
    /// 12): to the nearest place, within `maxShift` and
    /// `allowed`, where one of `blocks` (the rows and the heading over them, top to bottom) starts
    /// on `restLine` just under the top bar's edge (`topEdge`), nothing is cut by that edge, and
    /// the fade needs no solid part. With its rows spaced for that line (`rowGap`), every such
    /// place does. Positive moves the content up. `nil` when it's fine where it is or no such
    /// place is near.
    static func freeShift(
        _ rows: [Row], blocks: [ClosedRange<CGFloat>], barTop: CGFloat, topEdge: CGFloat, restLine: CGFloat,
        allowed: ClosedRange<CGFloat>, maxShift: CGFloat = maxRestShift
    ) -> CGFloat? {
        func cutAtTop(_ shift: CGFloat) -> Bool {
            blocks.contains { block in
                block.lowerBound - shift < topEdge - 0.5 && block.upperBound - shift > topEdge + 0.5
            }
        }
        guard !fit(rows, barTop: barTop).isClean || cutAtTop(0) else { return nil }
        let candidates =
            blocks.map { $0.lowerBound - restLine }
            .filter { allowed.contains($0) && abs($0) <= maxShift }
            .sorted { abs($0) < abs($1) }
        if let clean = candidates.first(where: { shift in
            !cutAtTop(shift) && fit(rows.map { $0.moved(by: -shift) }, barTop: barTop).isClean
        }) {
            return clean
        }
        // Cut by the top bar with no clean place near (the page's end on an SE: Orange half
        // under the bar): whole under the bar comes first, the fade's solid part doing the rest.
        guard cutAtTop(0) else { return nil }
        return candidates.first { !cutAtTop($0) }
    }

    /// How far under the top bar's edge a shared recipe's page rests a row or its heading.
    static let freeRestInset: CGFloat = DS.Space.xxs
    /// A shared recipe's rows: usually `DS.Space.l` apart, and nothing extra above the heading,
    /// up to about a row more as the page opens (half a row left an iPad in portrait with a
    /// 36-point blank band as the page opened).
    static let usualStarterRowGap: CGFloat = DS.Space.l
    static let starterListGapRange: ClosedRange<CGFloat> = 0...60

    // MARK: Spacing

    /// A row's height and how far down it its name ends: what doesn't change as rows move.
    struct Shape: Equatable, Sendable {
        var height: CGFloat
        var nameOffset: CGFloat

        init(height: CGFloat, nameOffset: CGFloat) {
            self.height = height
            self.nameOffset = nameOffset
        }

        init(_ row: Row) {
            self.init(height: row.bottom - row.top, nameOffset: row.nameBottom - row.top)
        }

        /// `shapes` with every row of the usual height (the most common) taking the usual name
        /// offset among them: a row's frame and its name's bottom are measured apart, and one a
        /// frame behind the other read as a new shape and spaced the rows again. A taller row (a
        /// name on two lines, "Made with…") keeps its own: on an SE "Shawarma Seasoning Blend"
        /// wraps, and its real height and name decide where the rows after it rest.
        static func settled(_ shapes: [Shape]) -> [Shape] {
            func mostCommon(_ values: [CGFloat]) -> CGFloat? {
                Dictionary(grouping: values, by: { $0 }).max { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }?
                    .key
            }
            guard let height = mostCommon(shapes.map(\.height)) else { return shapes }
            let usual = shapes.filter { abs($0.height - height) < 1 }
            guard let offset = mostCommon(usual.map(\.nameOffset)) else { return shapes }
            return shapes.map { abs($0.height - height) < 1 ? Shape(height: $0.height, nameOffset: offset) : $0 }
        }
    }

    /// The space between rows: usually `DS.Space.ml`, within several points either way.
    static let usualRowGap: CGFloat = DS.Space.ml
    static let rowGapRange: ClosedRange<CGFloat> = 9...22
    /// The space above the list, under the serving size: usually `DS.Space.xl`. Past
    /// `maxListGap` the rest goes above the allergens instead (`IngredientSpacing`), so neither
    /// gap grows past about half a row: with 32 at most, the tab as it opened on an SE still left
    /// 33 points of solid fade above the bar.
    static let usualListGap: CGFloat = DS.Space.xl
    static let listGapRange: ClosedRange<CGFloat> = 12...46
    static let maxListGap: CGFloat = 32

    /// Rows of `shapes`, `rowGap` apart (closer around a taller row, `gaps`), the first starting
    /// at `top`.
    static func laidOut(_ shapes: [Shape], rowGap: CGFloat, from top: CGFloat) -> [Row] {
        let between = gaps(shapes, rowGap: rowGap)
        var rows: [Row] = []
        var y = top
        for (index, shape) in shapes.enumerated() {
            rows.append(Row(top: y, nameBottom: y + shape.nameOffset, bottom: y + shape.height))
            y += shape.height + (index < between.count ? between[index] : rowGap)
        }
        return rows
    }

    /// The space after each row but the last: `rowGap`, less on both sides of a row taller than
    /// the usual one (a name on two lines), by half its extra height each, down to `minRowGap`;
    /// where that much less won't fit, more by half of what's left of a whole row each, up to
    /// `maxRowGapAroundTall`.
    /// So the rows after it stand where they would without it, and every stop keeps the bar's
    /// edge on a row's amount ("Shawarma Seasoning Blend" on an SE left a 37-point blank band
    /// over the bar; Hark's build 123 review, round 12).
    static func gaps(_ shapes: [Shape], rowGap: CGFloat) -> [CGFloat] {
        guard shapes.count > 1 else { return [] }
        let counts = Dictionary(grouping: shapes.map(\.height), by: { $0 })
        guard let usual = counts.max(by: { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) })?.key
        else { return Array(repeating: rowGap, count: shapes.count - 1) }
        var gaps = Array(repeating: rowGap, count: shapes.count - 1)
        let pitch = usual + rowGap
        for (index, shape) in shapes.enumerated() where shape.height > usual + 1 {
            let sides = [index - 1, index].filter { $0 >= 0 && $0 < gaps.count }
            guard !sides.isEmpty else { continue }
            let extra = shape.height - usual
            let room = sides.map { gaps[$0] - minRowGap }.min() ?? 0
            let shrink = extra / CGFloat(sides.count)
            // Closer by the extra height where the gaps have room for it. Where they don't (a
            // tall row against close rows: 83 points with gaps of 10 on an SE), further apart by
            // what's left of a whole row, so the rows after it are a row on and still in step.
            // Out of step, a stop left a 33-point blank band over the bar (build 133's matrix).
            let grow = (pitch * (extra / pitch).rounded(.up) - extra) / CGFloat(sides.count)
            let change: CGFloat
            if shrink <= room + 0.01 {
                change = -shrink
            } else if grow > 0.01, sides.allSatisfy({ gaps[$0] + grow <= maxRowGapAroundTall }) {
                change = grow
            } else {
                change = -room
            }
            for side in sides { gaps[side] = max(gaps[side] + change, minRowGap) }
        }
        return gaps
    }

    /// The least space between two rows, around a taller row.
    static let minRowGap: CGFloat = 4
    /// The most space beside a taller row, when the rows after it move a row on to stay in step.
    static let maxRowGapAroundTall: CGFloat = 40

    /// How far the screen may be off what the spacing was worked out for (a name a fraction of a
    /// point lower, a pitch rounded to the pixel) and the stop still need no solid part: on the
    /// Duo a name 0.5 points lower than reckoned put a 45-point solid band over the bar.
    static let spacingMargin: CGFloat = 2

    /// The most solid `fit` needs for `rows` over a bar at `barTop`, give or take
    /// `spacingMargin`.
    static func solidWithMargin(_ rows: [Row], barTop: CGFloat) -> CGFloat {
        [-spacingMargin, 0, spacingMargin].map { fit(rows, barTop: barTop + $0).solid }.max() ?? 0
    }

    /// How much solid a stop's fade needs with rows `rowGap` apart, a row's top `restSpan` above
    /// the bar, over every row a stop can rest on while the list goes on past the bar; and how
    /// many of those stops need one.
    static func restCost(_ shapes: [Shape], rowGap: CGFloat, restSpan: CGFloat) -> (stops: Int, solid: CGFloat) {
        let rows = laidOut(shapes, rowGap: rowGap, from: 0)
        var stops = 0
        var solid: CGFloat = 0
        for row in rows {
            let moved = rows.map { $0.moved(by: -row.top) }
            guard let last = moved.last, last.bottom > restSpan - usualFade + 0.5 else { break }
            let worst = solidWithMargin(moved, barTop: restSpan)
            if worst >= 0.5 {
                stops += 1
                solid += worst
            }
        }
        return (stops, solid)
    }

    /// The space between rows for a page whose stops rest a row's top `restSpan` above the bar:
    /// the nearest to the usual within `rowGapRange` where no stop needs a solid part, else the
    /// one that needs the least. It turns on the screen and the rows alone, so every recipe's
    /// rows stand alike on one screen.
    static func rowGap(
        _ shapes: [Shape], restSpan: CGFloat, usual: CGFloat = usualRowGap, range: ClosedRange<CGFloat> = rowGapRange
    ) -> CGFloat {
        guard !shapes.isEmpty, restSpan > 0 else { return usual }
        let gaps = stride(from: range.lowerBound, through: range.upperBound, by: 0.5)
        let scored = gaps.map { gap in
            let cost = restCost(shapes, rowGap: gap, restSpan: restSpan)
            return (gap: gap, stops: cost.stops, solid: cost.solid)
        }
        return scored.min { a, b in
            (a.stops, a.solid, abs(a.gap - usual)) < (b.stops, b.solid, abs(b.gap - usual))
        }?.gap ?? usual
    }

    /// The space above the list for a page that rests with the serving size `topSpan` above the
    /// bar (the Ingredients tab as it opens): the nearest to the usual within `listGapRange`
    /// where that stop needs no solid part, else the one that needs the least.
    static func listGap(
        _ shapes: [Shape], rowGap: CGFloat, topSpan: CGFloat, usual: CGFloat = usualListGap,
        range: ClosedRange<CGFloat> = listGapRange
    ) -> CGFloat {
        guard !shapes.isEmpty else { return usual }
        let gaps = stride(from: range.lowerBound, through: range.upperBound, by: 1)
        let scored = gaps.map { gap in
            (gap: gap, solid: solidWithMargin(laidOut(shapes, rowGap: rowGap, from: gap), barTop: topSpan))
        }
        return scored.min { a, b in
            (a.solid, abs(a.gap - usual)) < (b.solid, abs(b.gap - usual))
        }?.gap ?? usual
    }
}

/// One ingredient: a round photo, the name, the amount, and what it contains. Left out, it's
/// struck through and greyed with a Put Back button; otherwise a member who may change the plan
/// can leave it out of this week's meal, this dish every time, or every dish.
struct IngredientRow: View {
    let line: IngredientLine
    var state: RecipeIngredientState? = nil
    var canEdit = false
    /// Whether "Just This Once" is offered: the recipe is planned this week.
    var canSkipOnce = false
    var isWorking = false
    var leaveOut: (IngredientLeaveOut) -> Void = { _ in }
    var putBack: () -> Void = {}
    /// The coordinate space the name's bottom is reported in (`onNameBottom`), for the bottom
    /// bar's fade (`IngredientPeek`). `nil` reports nothing.
    var frameSpace: String? = nil
    var onNameBottom: (CGFloat) -> Void = { _ in }
    /// The sauce, paste or blend this line names, when the household can buy or make it.
    var specialty: SpecialtyIngredient? = nil
    /// Buy it (`false`) or make it yourself (`true`).
    var buyOrMake: (Bool) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isLeftOut: Bool { state?.isLeftOut == true }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.m))
        layout {
            details
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if let specialty, !isLeftOut, !isWorking {
                buyOrMakeMenu(specialty)
            }
            actions
        }
    }

    /// Buy or Make, for a sauce or blend: bought ready-made unless the household makes it.
    private func buyOrMakeMenu(_ specialty: SpecialtyIngredient) -> some View {
        let isMade = SpecialtyBuyOrMake.isMade(specialty)
        return Menu {
            Button {
                buyOrMake(false)
            } label: {
                Label("Buy It", systemImage: isMade ? "cart" : "checkmark")
            }
            if SpecialtyBuyOrMake.makeOptionID(specialty) != nil {
                Button {
                    buyOrMake(true)
                } label: {
                    Label("Make It Yourself", systemImage: isMade ? "checkmark" : "frying.pan")
                }
            }
        } label: {
            Text(isMade ? "Make" : "Buy")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.Colors.accent)
                .frame(minWidth: DS.Size.tapTarget, minHeight: DS.Size.tapTarget)
        }
        .accessibilityLabel(isMade ? "\(line.name): you make it" : "\(line.name): you buy it")
        .accessibilityHint("Choose whether to buy it or make it yourself.")
        .accessibilityIdentifier("BuyOrMake")
    }

    @ViewBuilder
    private var actions: some View {
        if isWorking {
            ProgressView()
        } else if canEdit, isLeftOut {
            Button("Put Back", action: putBack)
                .buttonStyle(.dsSecondary(.small))
                .accessibilityLabel("Put \(line.name) Back")
        } else if canEdit {
            Menu {
                let isComponent = state?.isComponent == true
                Section(isComponent ? "Don’t Make \(line.name)" : "Skip \(line.name)") {
                    if canSkipOnce {
                        Button("Just This Once", systemImage: "calendar") { leaveOut(.thisOnce) }
                    }
                    Button("This Dish, Always", systemImage: "fork.knife") { leaveOut(.thisDish) }
                }
                // The big one: set apart, in red.
                Section {
                    Button(
                        isComponent ? "Never Make It" : "Every Dish, Forever", systemImage: "nosign",
                        role: .destructive
                    ) { leaveOut(.everyDish) }
                }
            } label: {
                // The full accent, not a faded tint: an icon that acts needs 3:1 (build 122).
                Image(systemName: "minus.circle")
                    .imageScale(.large)
                    .foregroundStyle(DS.Colors.accent)
                    .frame(minWidth: DS.Size.tapTarget, minHeight: DS.Size.tapTarget)
            }
            .accessibilityLabel(state?.isComponent == true ? "Don’t Make \(line.name)" : "Skip \(line.name)")
        }
    }

    /// The name in the one size every row's name has, on two lines where it's long: a name a
    /// size smaller stood out from the rest ("Shawarma Seasoning Blend" on an SE, Hark's build 123
    /// review, round 12). The taller row's own height and name decide where the rows after it
    /// rest (`IngredientPeek.Shape.settled`).
    private var name: some View {
        nameText(RecipeFormat.displayName(line.shownNameWithNote), font: .headline)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func nameText(_ text: String, font: Font) -> some View {
        Text(text)
            .font(font)
            .strikethrough(isLeftOut)
            .foregroundStyle(isLeftOut ? DS.Colors.secondaryText : Color.primary)
    }

    private var details: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            IngredientPhoto(url: line.imageURL, name: line.name)
                .opacity(isLeftOut ? 0.4 : 1)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                name
                    .onGeometryChange(for: CGFloat?.self) { proxy in
                        frameSpace.map { proxy.frame(in: .named($0)).maxY }
                    } action: { bottom in
                        if let bottom { onNameBottom(bottom) }
                    }
                    .qaMarker(QAMarkers.ingredientName, label: line.name, isShown: true)
                HStack(spacing: DS.Space.xs) {
                    if let amount = line.amount {
                        Text(RecipeFormat.kitchenFractions(amount))
                            .font(.subheadline)
                            .strikethrough(isLeftOut)
                            .foregroundStyle(Color.secondary)
                    }
                    if line.isPantryStaple {
                        Text("Pantry")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary)
                            .padding(.horizontal, DS.Space.xs)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: .capsule)
                            .accessibilityLabel("Pantry staple")
                    }
                }
                .qaMarker(
                    QAMarkers.ingredientAmount, label: line.name, isShown: line.amount != nil || line.isPantryStaple)
                if let component = state?.component, !component.parts.isEmpty {
                    // The component's own ingredients, clumped under its name.
                    Text("Made with \(component.parts.formatted(.list(type: .and)))")
                        .font(.caption)
                        .strikethrough(isLeftOut)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let text = state?.leftOutText {
                    Label(text, systemImage: "minus.circle")
                        .font(.caption)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                if !line.allergens.isEmpty {
                    Text("Contains: \(line.allergens.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Nutrition

/// Per-serving nutrition in label order.
struct RecipeNutritionSection: View {
    let recipe: Recipe
    /// Opens the nutrition editor, on a recipe the household added and may change.
    var onAdd: (() -> Void)? = nil

    var body: some View {
        let nutrients = MenuFormat.orderedNutrition(recipe.nutritionValues)
        VStack(alignment: .leading, spacing: DS.Space.l) {
            if nutrients.isEmpty {
                // Compact and leading, like the section with values: the centered empty view's
                // padding pushed Add Nutrition half under the bottom bar on an iPad on its side
                // (Hark's review, build 122 round 4).
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text("No Nutrition Values")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .dsRestText(.lines, font: .title3.weight(.semibold))
                    Text(
                        onAdd == nil
                            ? "This recipe didn’t come with nutrition information."
                            : "Add calories, protein and more for one serving."
                    )
                    .foregroundStyle(DS.Colors.secondaryText)
                    .dsRestText(.lines, font: .body)
                }
                .dsFadesAtBarEdge()
                if let onAdd {
                    Button("Add Nutrition", systemImage: "plus", action: onAdd)
                        .buttonStyle(.dsPrimary(.small))
                        .dsRestText(.whole)
                }
            } else {
                Text("Nutrition Values")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .dsRestText(.lines, font: .title3.weight(.semibold))
                    .dsFadesAtBarEdge()
                VStack(spacing: 0) {
                    ForEach(Array(nutrients.enumerated()), id: \.offset) { index, nutrient in
                        HStack {
                            Text(nutrient.name)
                                .foregroundStyle(Color.primary)
                            Spacer(minLength: 12)
                            Text(MenuFormat.nutrientAmount(nutrient))
                                .monospacedDigit()
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                        .accessibilityElement(children: .combine)
                        // Its line, inside the row's padding, so the bottom bar's fade can rest
                        // between two rows (`DSRestText`); outside the combined element, so the
                        // UI tests read the same line the page does.
                        .dsRestText(.lines, font: .body)
                        .padding(.vertical, DS.Space.sm)
                        .dsFadesAtBarEdge()
                        if index < nutrients.count - 1 {
                            Divider()
                        }
                    }
                }
                Text("Per serving, as published with the recipe. Values are approximate.")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .dsRestText(.lines, font: .footnote)
                    .dsFadesAtBarEdge()
            }
        }
    }
}

// MARK: - Steps

/// The numbered cooking steps, with their photos, behind a disclosure row.
///
/// When the server has rendered the steps (`instructions`), those are shown instead of the
/// recipe's own text: they name what the household actually buys or makes and bold every
/// ingredient with its amount. Without them — an older server, or a load that failed — the
/// recipe's own steps still read.
struct CookingStepsSection: View {
    let steps: [RecipeStep]
    var instructions: RecipeInstructions?
    var chooseSpecialty: ((InstructionSpecialtyRef) -> Void)?
    @Binding var isExpanded: Bool

    private var count: Int { instructions?.steps.count ?? steps.count }

    // A header button and the steps under it, so the whole header row is one tap target.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack {
                    Text("Cooking Steps")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    Text("\(count)")
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: DS.Size.tapTarget)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Rests whole above the bottom bar's fade or under the bar, never half faded
            // (Hark's build 123 review, round 12: "Cooking Steps" half under it on an iPad).
            .dsRestText(.whole)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isExpanded ? "Shown" : "Hidden")
            .accessibilityHint(isExpanded ? "Hides the steps" : "Shows the steps")
            if isExpanded {
                VStack(alignment: .leading, spacing: DS.Space.xl) {
                    if let instructions, !instructions.steps.isEmpty {
                        ForEach(instructions.steps) { step in
                            InstructionStepRow(step: step)
                        }
                        InstructionSubstitutionsFooter(instructions: instructions, chooseSpecialty: chooseSpecialty)
                        SafeTemperaturesFooter(instructions: instructions)
                    } else {
                        ForEach(steps) { step in
                            RecipeStepRow(step: step)
                        }
                    }
                }
                .padding(.top, DS.Space.m)
            }
        }
    }
}

struct RecipeStepRow: View {
    let step: RecipeStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Text(step.index.formatted())
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(minWidth: 20, alignment: .trailing)
                .accessibilityLabel("Step \(step.index)")
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                Text(step.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .dsRestText(.lines, font: .body)
                if let url = step.imageURL {
                    RecipePhoto(url: url, aspectRatio: 16.0 / 9.0, pointWidth: 340, cornerRadius: DS.Radius.medium)
                }
            }
        }
    }
}

/// A section heading on the recipe screen.
struct DetailSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .dsRestText(.lines, font: .title3.weight(.semibold))
            content
        }
    }
}

#Preview("Ingredients") {
    ScrollView {
        RecipeIngredientsSection(recipe: RecipePreviewData.recipe, servings: .constant(2))
            .padding(DS.Space.l)
    }
    .menuPreviewEnvironment()
}

#Preview("Nutrition") {
    ScrollView {
        RecipeNutritionSection(recipe: RecipePreviewData.recipe)
            .padding(DS.Space.l)
    }
}
