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
                .foregroundStyle(.orange)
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
                    .foregroundStyle(Color.secondary)
                    .dsFadesAtBarEdge()
            }
            if !recipe.utensils.isEmpty {
                DetailSection("Utensils") {
                    Text(recipe.utensils.formatted(.list(type: .and)))
                        .foregroundStyle(Color.secondary)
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
                        .foregroundStyle(Color.secondary)
                } else {
                    Text(RecipeFormat.timesOrdered(recipe.timesOrdered))
                        .foregroundStyle(Color.secondary)
                    ForEach(recipe.orderWeeks.reversed().prefix(6), id: \.self) { week in
                        Text(ISOWeek(week)?.weekOf(weekStartsOn: households.weekStartsOn) ?? week)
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
        VStack(alignment: .leading, spacing: DS.Space.xl) {
            if !recipe.allergens.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text("Allergens")
                        .font(.subheadline.weight(.semibold))
                    Text(recipe.allergens.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                }
                .accessibilityElement(children: .combine)
                .dsFadesAtBarEdge()
            }
            servingPicker(count: states.count)
                .dsFadesAtBarEdge()
            // Every row the same height, imported or typed: the bottom bar's fade moves to the
            // rows instead (Hark's build 123 review, round 11).
            VStack(alignment: .leading, spacing: DS.Space.ml) {
                ForEach(states) { state in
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
                        }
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
                }
            }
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
    }
}

/// The ingredient list against the bottom bar's fade, wherever the list rests: the last row
/// that shows whole reads clearly, and the next row's name shows whole above the fade, the rest
/// of that row going on under it, so the list never looks finished when it goes on. The recipe
/// pages showed the next row hidden in the fade, or a blank band and nothing under it, on every
/// device (Hark's build 123 review, rounds 9 to 11).
///
/// The rows keep their height and spacing everywhere; the fade's height gives instead, within
/// `fadeRange`, so its top falls just under the name of the row it crosses. A page that can
/// rest only with its rows lined up under a pinned bar (the recipe page) also moves its stops
/// to rows where that works (`restShift`).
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

    /// How tall the bottom bar's fade may be: from a short fade to a little more than a row, a
    /// row's height and spacing apart, so wherever the rows rest one height fits.
    static let fadeRange: ClosedRange<CGFloat> = 12...72
    /// The fade's usual height, kept where it already reads right.
    static let usualFade: CGFloat = DS.Size.edgeFade
    /// How far the next row's name stays above the fade's top, at least and at most: the rest of
    /// that row (its amount) starts in the fade, so the row plainly goes on. With its amount
    /// above the fade's top too, the top of a fade barely veils it: the row read as whole and the
    /// row after it was the one hidden (Sour Cream, then nothing, on a large iPhone).
    static let nameClear: CGFloat = 1
    static let maxNameClear: CGFloat = 5

    /// Whether the list reads right with the fade starting at `fadeTop` over a bar starting at
    /// `barTop`: the first row that doesn't end above the fade has its name just above it
    /// (`nameClear` to `maxNameClear`), the rest of the row in the fade. Fine when the whole list ends above the fade, or the list
    /// hasn't started showing yet (even the shortest fade would cover its first name).
    static func reads(_ rows: [Row], fadeTop: CGFloat, barTop: CGFloat) -> Bool {
        let sorted = rows.sorted { $0.top < $1.top }
        guard let first = sorted.first, first.nameBottom <= barTop - fadeRange.lowerBound - nameClear else {
            return true
        }
        guard let next = sorted.first(where: { $0.bottom > fadeTop + 0.5 }) else { return true }
        return next.nameBottom <= fadeTop - nameClear && next.nameBottom >= fadeTop - maxNameClear
    }

    /// The fade's height for rows resting where `rows` are, over a bar starting at `barTop`: the
    /// shortest within `fadeRange` that reads right, so the row cut is the lowest whose name
    /// fits above the bar and the fade below it is as short as it can be. A taller one left a
    /// solid band under the cut row and hid the row after it (Hark's build 123 review, round 11).
    /// The usual height where the whole list ends above it or hasn't started showing. `nil` when
    /// none reads right.
    static func fadeHeight(_ rows: [Row], barTop: CGFloat) -> CGFloat? {
        let usualTop = barTop - usualFade
        guard let first = rows.min(by: { $0.top < $1.top }),
            first.nameBottom <= barTop - fadeRange.lowerBound - nameClear,
            !rows.allSatisfy({ $0.bottom <= usualTop + 0.5 })
        else { return usualFade }
        // Where the fade's top may lie changes only at these lines: the shortest height that
        // reads right is one of them or the range's end.
        var edges: [CGFloat] = []
        for row in rows {
            edges += [row.nameBottom + nameClear, row.nameBottom + maxNameClear, row.bottom]
        }
        var heights = [fadeRange.lowerBound, fadeRange.upperBound]
        for edge in edges {
            // A quarter point either side, so the comparisons never turn on rounding.
            heights += [barTop - edge - 0.25, barTop - edge + 0.25]
        }
        return
            heights
            .filter { fadeRange.contains($0) }
            .sorted()
            .first { reads(rows, fadeTop: barTop - $0, barTop: barTop) }
    }

    /// How far above the cut row's bottom the fade's veil lightens (`lightFrom`): under its
    /// amount, over the rim of its photo.
    static let lightenAbove: CGFloat = 4

    /// Where the fade's veil lightens, in points down from the fade's top, for rows resting
    /// where `rows` are under a fade `fadeHeight` tall over a bar starting at `barTop`
    /// (`DSEdgeFade.cutStops(height:lightFrom:)`): just above the bottom of the row the fade
    /// cuts. Its amount stays thickly veiled, so it never reads as whole; past it the gap and
    /// the row after it show through a lighter veil. Under the thick veil the gap after the cut
    /// row, the next photo's pale rim and the start of its name all read as nothing, a blank
    /// band of 25 to 30 points wherever the bar crossed the row after it (Hark's build 123
    /// review, round 11: Salt, then white, then Black Pepper sliced by the bar). `nil` when the
    /// fade cuts no row, or ends before the cut row does.
    static func lightFrom(_ rows: [Row], barTop: CGFloat, fadeHeight: CGFloat) -> CGFloat? {
        let fadeTop = barTop - fadeHeight
        let sorted = rows.sorted { $0.top < $1.top }
        guard let first = sorted.first, first.nameBottom <= barTop - fadeRange.lowerBound - nameClear,
            let cut = sorted.first(where: { $0.bottom > fadeTop + 0.5 })
        else { return nil }
        let from = max(cut.bottom - lightenAbove - fadeTop, cut.nameBottom + nameClear - fadeTop, 0)
        guard from <= fadeHeight - DSEdgeFade.cutSolid - DSEdgeFade.lightTurn else { return nil }
        return from
    }

    /// How far to move a list that rests with `rows` where no fade height reads right
    /// (`fadeHeight`), so that one does: to the nearest place where a row's top lies on
    /// `restLine` (where a row rests whole under a pinned bar), within `allowed`. Positive moves
    /// the content up. 0 when `current` is true and it reads right where it is; `nil` when no
    /// place within `allowed` works.
    static func restShift(
        _ rows: [Row], barTop: CGFloat, restLine: CGFloat, allowed: ClosedRange<CGFloat>, current: Bool = true
    ) -> CGFloat? {
        var shifts: [CGFloat] = current ? [0] : []
        shifts += rows.map { $0.top - restLine }
        return
            shifts
            .filter { allowed.contains($0) }
            .sorted { abs($0) < abs($1) }
            .first { shift in fadeHeight(rows.map { $0.moved(by: -shift) }, barTop: barTop) != nil }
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
            actions
        }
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

    private var details: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            IngredientPhoto(url: line.imageURL, name: line.name)
                .opacity(isLeftOut ? 0.4 : 1)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(RecipeFormat.displayName(line.nameWithNote))
                    .font(.headline)
                    .strikethrough(isLeftOut)
                    .foregroundStyle(isLeftOut ? Color.secondary : Color.primary)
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
                if let component = state?.component, !component.parts.isEmpty {
                    // The component's own ingredients, clumped under its name.
                    Text("Made with \(component.parts.formatted(.list(type: .and)))")
                        .font(.caption)
                        .strikethrough(isLeftOut)
                        .foregroundStyle(Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let text = state?.leftOutText {
                    Label(text, systemImage: "minus.circle")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                if !line.allergens.isEmpty {
                    Text("Contains: \(line.allergens.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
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
                    Text(
                        onAdd == nil
                            ? "This recipe didn’t come with nutrition information."
                            : "Add calories, protein and more for one serving."
                    )
                    .foregroundStyle(DS.Colors.secondaryText)
                }
                .dsFadesAtBarEdge()
                if let onAdd {
                    Button("Add Nutrition", systemImage: "plus", action: onAdd)
                        .buttonStyle(.dsPrimary(.small))
                }
            } else {
                Text("Nutrition Values")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .dsFadesAtBarEdge()
                VStack(spacing: 0) {
                    ForEach(Array(nutrients.enumerated()), id: \.offset) { index, nutrient in
                        HStack {
                            Text(nutrient.name)
                                .foregroundStyle(Color.primary)
                            Spacer(minLength: 12)
                            Text(MenuFormat.nutrientAmount(nutrient))
                                .monospacedDigit()
                                .foregroundStyle(Color.secondary)
                        }
                        .padding(.vertical, DS.Space.sm)
                        .accessibilityElement(children: .combine)
                        .dsFadesAtBarEdge()
                        if index < nutrients.count - 1 {
                            Divider()
                        }
                    }
                }
                Text("Per serving, as published with the recipe. Values are approximate.")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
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
                        .foregroundStyle(Color.secondary)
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
