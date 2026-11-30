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
    /// Where the bottom bar's fade starts when the page rests with the tab picker pinned, in the
    /// coordinate space `peekSpace`: the rows' spacing gives a little so the row after the last
    /// whole one peeks out above the fade (`IngredientPeek`). `nil` leaves the spacing as it is.
    var peekLine: CGFloat? = nil
    var peekSpace: String? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var rowHeights: [String: CGFloat] = [:]
    @State private var listTop: CGFloat?

    private var options: [Int] { recipe.servingOptions }

    /// The extra room between rows for the peek (`IngredientPeek.extraSpacing`), 0 until every
    /// row has been measured.
    private func peekExtra(_ states: [RecipeIngredientState]) -> CGFloat {
        guard let peekLine, let listTop else { return 0 }
        let heights = states.map { rowHeights[$0.id] ?? 0 }
        guard !heights.contains(0) else { return 0 }
        return IngredientPeek.extraSpacing(
            heights: heights, spacing: DS.Space.ml, listTop: listTop, fadeTop: peekLine)
    }

    var body: some View {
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
            servingPicker
                .dsFadesAtBarEdge()
            let lines = recipe.ingredientLines(servings: servings ?? options.first ?? 0)
            let states = RecipeIngredientStates.make(lines: lines, instructions: instructions)
            VStack(alignment: .leading, spacing: DS.Space.ml + peekExtra(states)) {
                ForEach(states) { state in
                    // Each row fades out whole under the pinned picker, never cut in half.
                    IngredientRow(
                        line: state.line, state: state, canEdit: canEdit && state.canLeaveOut,
                        canSkipOnce: canSkipOnce, isWorking: working.contains(state.id),
                        leaveOut: { leaveOut(state, $0) }, putBack: { putBack(state) }
                    )
                    .dsFadesAtBarEdge()
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        if rowHeights[state.id] != height { rowHeights[state.id] = height }
                    }
                }
            }
            // The list's top, which its own spacing never moves.
            .onGeometryChange(for: CGFloat?.self) { proxy in
                peekSpace.map { proxy.frame(in: .named($0)).minY }
            } action: { top in
                if listTop != top { listTop = top }
            }
        }
    }

    @ViewBuilder
    private var servingPicker: some View {
        if showsServingPicker, options.count > 1, let selected = servings {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(MenuFormat.servings(selected).capitalized)
                    .font(.headline)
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
            Text(MenuFormat.servings(shown).capitalized)
                .font(.headline)
        }
    }
}

/// The recipe page's ingredient list at rest, with the tab picker pinned: the row after the last
/// whole one always peeks out above the bottom bar's fade, so the list never looks finished
/// when it goes on. The imported recipe's 17 ingredients showed 7 whole and then a blank band
/// on a large iPhone, the eighth hidden in the fade (Hark's build 123 review, round 10, item 1).
/// Where the rows fall depends on the screen, the bar and what sits above the list, so the
/// spacing between rows gives a little, never more than `range` from the usual.
nonisolated enum IngredientPeek {
    /// The ingredient photo's size: a taller row (one with "Made with…") centers it.
    static let photoSize: CGFloat = 48
    /// How much of the peeking row shows clear above the fade, from its photo's top: its name.
    static let minShown: CGFloat = 16
    /// How much of it stays under the fade and the bar, so it plainly goes on: the fade's top is
    /// nearly clear, and with 23 points under it a large iPhone's row still read as whole.
    static let minHidden: CGFloat = 26
    /// How far the room between rows may change.
    static let range: ClosedRange<CGFloat> = -8...12

    /// The rows' tops, `heights` tall and `spacing` apart, from `listTop`.
    static func tops(heights: [CGFloat], spacing: CGFloat, listTop: CGFloat) -> [CGFloat] {
        var top = listTop
        return heights.map { height in
            defer { top += height + spacing }
            return top
        }
    }

    /// Whether a row at `top`, `height` tall, peeks out above a fade starting at `fadeTop`.
    static func peeks(top: CGFloat, height: CGFloat, fadeTop: CGFloat) -> Bool {
        let inset = max(0, (height - photoSize) / 2)
        return top + inset <= fadeTop - minShown && top + height >= fadeTop + minHidden
    }

    /// Whether the list, laid out so, reads right at rest: it ends above the fade, or a row
    /// peeks out of it.
    static func readsRight(heights: [CGFloat], spacing: CGFloat, listTop: CGFloat, fadeTop: CGFloat) -> Bool {
        let tops = tops(heights: heights, spacing: spacing, listTop: listTop)
        guard let last = tops.last, let height = heights.last, last + height > fadeTop else { return true }
        return zip(tops, heights).contains { peeks(top: $0, height: $1, fadeTop: fadeTop) }
    }

    /// The least change to the room between rows (`spacing` as it is) that makes a row peek out
    /// above the fade at `fadeTop`: 0 when one already does, the list ends above the fade, or no
    /// change within `range` helps.
    static func extraSpacing(heights: [CGFloat], spacing: CGFloat, listTop: CGFloat, fadeTop: CGFloat) -> CGFloat {
        guard heights.count > 1,
            !readsRight(heights: heights, spacing: spacing, listTop: listTop, fadeTop: fadeTop)
        else { return 0 }
        let base = tops(heights: heights, spacing: spacing, listTop: listTop)
        var best: CGFloat?
        for index in 1..<heights.count {
            // Row `index` moves `index` times the change.
            let steps = CGFloat(index)
            let inset = max(0, (heights[index] - photoSize) / 2)
            let low = max((fadeTop + minHidden - heights[index] - base[index]) / steps, range.lowerBound)
            let high = min((fadeTop - minShown - inset - base[index]) / steps, range.upperBound)
            guard low <= high else { continue }
            // A point inside each end where there's room, so rounding never lands on the edge.
            let margin = min(1, (high - low) / 2)
            let change = min(max(0, low + margin), high - margin)
            if best.map({ abs(change) < abs($0) }) ?? true { best = change }
        }
        return best ?? 0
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
