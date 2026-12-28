import SwiftUI

/// For the UI tests: the recipe card and its steps.
enum RecipeCardIDs {
    static let card = "cook.recipeCard"
    /// The steps' grid.
    static let grid = "cook.recipeCard.grid"
    /// One line of a step's text as the card draws it, unseen: how tall its letters are.
    static let textLine = "cook.recipeCard.textLine"
    static func step(_ index: Int) -> String { "cook.recipeCard.step.\(index)" }
    /// A step's own part of its box: its number, text and photo, which never scroll or get cut.
    static func stepText(_ index: Int) -> String { "cook.recipeCard.step.\(index).text" }
    /// A step's own ingredients, inside its box, when the ingredients are listed by step.
    static func stepIngredients(_ index: Int) -> String { "cook.recipeCard.step.\(index).ingredients" }
    /// For the UI tests: how far a step's box is scrolled ("Scrolled 120").
    static func stepScroll(_ index: Int) -> String { "cook.recipeCard.step.\(index).scroll" }
    static let notes = "cook.recipeCard.notes"
    /// The side column's Have Ready list.
    static let haveReady = "cook.recipeCard.haveReady"
    /// On a phone on its side: the top bar, and what it opens to show.
    static let topBar = "cook.recipeCard.topBar"
    static let details = "cook.recipeCard.details"
    /// For the UI tests: whether the card's paper is light or dark ("Appearance: Light").
    static let paper = "cook.recipeCard.paper"
    /// The ingredients panel beside (or above) the steps, when it's showing.
    static let ingredients = "cook.recipeCard.ingredients"
    /// The bar button that hides or shows the ingredients panel.
    static let ingredientsButton = "cook.recipeCard.ingredientsButton"
    /// The tab on the screen's edge that brings a hidden panel back.
    static let ingredientsTab = "cook.recipeCard.ingredientsTab"
}

/// Every step on one screen, like the back of a meal-kit recipe card, with the ingredients beside
/// them like its front: made for an iPad on its stand, so several people can cook from it at
/// once. A pinch zooms in and a drag moves around.
///
/// The steps are a fixed grid, like a sheet of paper: 3 columns on anything on its side, 2 on an
/// upright iPad, read across, every box the same size and the whole grid on the screen. The text
/// is the size picked and is never shrunk to fit (issue 25): a step that's too long for its box
/// scrolls inside it, on its own, and each box keeps its place (`CardScrollMemory`). A tap picks
/// the step; a drag scrolls it. An upright phone gets one column of steps at their own heights,
/// and the card scrolls.
///
/// With the ingredients listed by step, each step's box lists its own under its text, and the side
/// column keeps only the dish, what no step uses, and the notes (build 140).
///
/// It uses the cooking screen's own pieces: the checklist, the step text with its bold amounts
/// and timers, and the same tap to mark the step you're on.
struct RecipeCardView: View {
    let dish: CookDish
    let session: CookSession
    /// By step puts each step's ingredients in its box; all together keeps one list beside them.
    var layout: CookIngredientLayout = .all
    let textSize: RecipeCardTextSize
    let showsPhotos: Bool
    @Binding var zoom: CGFloat
    @Binding var timerRequest: CookTimerRequest?
    /// Whether the ingredients panel is tucked away so the steps get the room. The cooking screen
    /// keeps it, so it survives a trip to Step by Step and back.
    var hidesIngredients: Binding<Bool> = .constant(false)
    /// The screen's bar buttons, shown in the slim top bar on a phone on its side, where the
    /// screen's own bar is hidden.
    var barLeading: AnyView? = nil
    var barTrailing: AnyView? = nil
    /// What floats over the steps (the timers), outside the card's layout, so it never changes
    /// the grid or its text size (issue 5).
    var floating: AnyView? = nil
    var timerLabel: (Int) -> String = { String(localized: "Step \($0)") }
    var startTimer: (CookTimerRequest, Int) -> Void = { _, _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    /// The card's height as laid out, in its own points, for the outer scroll's room.
    @State private var measured: CGFloat = 0
    /// The side column's own height, in the card's points.
    @State private var frontHeight: CGFloat = 0
    @GestureState private var pinch: CGFloat = 1
    /// On a phone on its side: whether the top bar is open to show the dish's details.
    @State private var showsDetails = false
    @State private var detailsHeight: CGFloat = 0
    /// Each step's box at its own height, by step, to tell the ones taller than the screen.
    @State private var naturalHeights: [Int: CGFloat] = [:]

    var body: some View {
        GeometryReader { outer in
            let slim = RecipeCardFit.slimTopBar(
                isPhone: UIDevice.current.userInterfaceIdiom == .phone, width: outer.size.width,
                height: outer.size.height)
            VStack(spacing: 0) {
                if slim {
                    RecipeCardTopBar(dish: dish, isOpen: $showsDetails, leading: barLeading, trailing: barTrailing)
                        .zIndex(1)
                }
                fittedCard(slim: slim)
                    .overlay(alignment: .leading) {
                        if !slim && hidesIngredients.wrappedValue { ingredientsTab }
                    }
                    .overlay { floating }
                    .overlay(alignment: .top) {
                        if slim && showsDetails { details }
                    }
            }
            // Closed again once the phone is upright, so it isn't open the next time it turns.
            .onChange(of: slim) { _, now in if !now { showsDetails = false } }
        }
        // Warm paper in light, as it always was in dark (issue 3): the shared cooking pieces
        // read their colors from the palette, and plain text is the card's ink.
        .environment(\.cookPalette, .card)
        .qaMarker(RecipeCardIDs.paper, label: AppAppearance.appliedLabel(colorScheme), isShown: true, behind: true)
        .foregroundStyle(DS.Colors.cardText)
        .tint(DS.Colors.cardTimer)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.card)
    }

    // MARK: Hiding the ingredients

    private func setIngredientsHidden(_ hidden: Bool) {
        withAnimation(.snappy(duration: 0.3)) { hidesIngredients.wrappedValue = hidden }
    }

    /// A swipe toward the edge tucks the panel away; one the other way, or a tap, brings it back.
    private func swipe(hideWhen leftward: Bool) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let across = value.translation.width, down = value.translation.height
                guard abs(across) > 60, abs(across) > abs(down) * 1.5 else { return }
                if (across < 0) == leftward { setIngredientsHidden(leftward) }
            }
    }

    /// The tab on the left edge that brings the ingredients back.
    private var ingredientsTab: some View {
        Button {
            setIngredientsHidden(false)
        } label: {
            Image(systemName: "chevron.right")
                .font(.headline)
                .foregroundStyle(DS.Colors.onAccent)
                .frame(width: 28, height: 72)
                .background(
                    UnevenRoundedRectangle(bottomTrailingRadius: DS.Radius.medium, topTrailingRadius: DS.Radius.medium)
                        .fill(DS.Colors.cardStepNumber))
                // A bigger touch area than the tab looks.
                .frame(width: 44, height: 88, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(swipe(hideWhen: false))
        .accessibilityLabel("Show Ingredients")
        .accessibilityIdentifier(RecipeCardIDs.ingredientsTab)
        .transition(.move(edge: .leading).combined(with: .opacity))
    }

    // MARK: Where everything goes

    /// The card's layout on a screen at a scale, in the card's own points unless it says screen.
    private struct Plan {
        /// The steps are a fixed grid on the screen; otherwise they're at their own heights and
        /// the card scrolls (an upright phone).
        var fills: Bool
        var scale: CGFloat
        /// The dish and its list beside the steps (on its side) or above them (upright); neither
        /// on a phone on its side, where the slim top bar holds them.
        var beside: Bool
        var above: Bool
        var columns: Int
        var width: CGFloat
        var padding: CGFloat
        var spacing: CGFloat
        var frontWidth: CGFloat
        /// The side column's height beside the steps, or the room it gets above them.
        var frontHeight: CGFloat
        var gridWidth: CGFloat
        var gridHeight: CGFloat
        var cell: CGSize
    }

    private func plan(screen: CGSize, slim: Bool) -> Plan {
        let fills = RecipeCardFit.gridFillsScreen(width: screen.width, height: screen.height)
        // The text is the size picked, never fitted to the screen.
        let scale = factor(textSize)
        let wide = RecipeCardFit.ingredientsBeside(width: screen.width, height: screen.height)
        let hidden = hidesIngredients.wrappedValue
        let beside = !slim && wide && !hidden
        let above = !slim && !wide && !hidden
        let steps = max(1, stepCells.count)
        // The margins and gaps keep their size on the screen at any scale.
        let padding = DS.Space.l / scale
        let spacing = DS.Space.m / scale
        let width = screen.width / scale
        let inner = width - 2 * padding
        let share = RecipeCardFit.sideShare(stepsHoldIngredients: stepsHoldIngredients)
        let frontWidth = beside ? max(RecipeCardFit.ingredientsMinWidth, inner * share) : inner
        let gridWidth = beside ? inner - frontWidth - padding : inner
        // As many columns as keep each box wide enough to read at this text size.
        let columns = RecipeCardFit.adaptiveColumns(
            steps: steps, gridWidth: gridWidth * scale, scale: scale, spacing: spacing * scale,
            most: RecipeCardFit.mostColumns(width: screen.width, height: screen.height))
        let rows = RecipeCardFit.gridRows(steps: steps, columns: columns)
        // Upright, the dish and its list take what they need, up to 40% of the screen, and scroll.
        let frontRoom = above ? min(frontHeight, screen.height * 0.4 / scale) : 0
        var gridHeight = screen.height / scale - 2 * padding
        if above { gridHeight -= frontRoom + padding }
        let cell = RecipeCardFit.cellSize(
            area: CGSize(width: gridWidth, height: gridHeight), columns: columns, rows: rows, spacing: spacing)
        return Plan(
            fills: fills, scale: scale, beside: beside, above: above,
            columns: columns, width: width,
            padding: padding, spacing: spacing, frontWidth: frontWidth,
            frontHeight: beside ? gridHeight : frontRoom, gridWidth: gridWidth, gridHeight: gridHeight,
            cell: cell)
    }

    /// The card sized to fit what's left of the screen. On a phone on its side (`slim`), the top
    /// bar holds the dish and what's listed with it, so the steps get the whole width.
    private func fittedCard(slim: Bool) -> some View {
        GeometryReader { geometry in
            let screen = CGSize(
                width: geometry.size.width, height: max(1, geometry.size.height))
            let plan = plan(screen: screen, slim: slim)
            let listed = listedSteps
            let shown = plan.scale * zoom * pinch
            ScrollView([.horizontal, .vertical]) {
                card(plan, listed: listed)
                    .frame(width: plan.width, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        measured = $0
                    }
                    .scaleEffect(shown, anchor: .topLeading)
                    .frame(
                        width: screen.width * zoom * pinch, height: max(measured * shown, 1), alignment: .topLeading)
            }
            .scrollIndicators(zoom > 1 || measured * plan.scale > screen.height + 1 ? .automatic : .hidden)
            .defaultScrollAnchor(.topLeading)
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .simultaneousGesture(magnify)
        }
    }

    /// What the card's side column shows, opened from the top bar on a phone on its side: Save
    /// Some for Later and Have Ready (or the whole list) on the left, Cook To and My Notes on the
    /// right. It lies over the steps and scrolls when it's taller than the screen.
    private var details: some View {
        GeometryReader { geometry in
            ScrollView {
                HStack(alignment: .top, spacing: DS.Space.xl) {
                    VStack(alignment: .leading, spacing: DS.Space.l) {
                        if stepsHoldIngredients {
                            if !dish.saveForLater.isEmpty {
                                CookSaveForLaterCard(notes: dish.saveForLater)
                            }
                            haveReady
                        } else {
                            CookIngredientList(dish: dish, session: session, layout: .all)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: DS.Space.l) {
                        if let instructions = dish.instructions {
                            SafeTemperaturesFooter(instructions: instructions)
                        }
                        RecipeCardNotes(recipeID: dish.recipe.id)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .padding(DS.Space.l)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    detailsHeight = $0
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(detailsHeight, 1), geometry.size.height))
            .background(DS.Colors.cardBox)
            .overlay(alignment: .bottom) { CardRule() }
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.details)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// What to gather before the first step, by step.
    @ViewBuilder
    private var haveReady: some View {
        if groups.contains(where: { $0.index == 0 }) {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(CookStepGroupTitle.text(0))
                    .font(DS.Typography.sectionTitle)
                    .foregroundStyle(DS.Colors.cardStepNumber)
                    .accessibilityAddTraits(.isHeader)
                CookIngredientList(dish: dish, session: session, layout: .byStep, cardStep: 0)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(RecipeCardIDs.haveReady)
            }
        }
    }

    // MARK: Text size

    /// The text size picked in the menu, a little larger again for a larger Dynamic Type size.
    private func factor(_ size: RecipeCardTextSize) -> CGFloat {
        let typeBoost: CGFloat =
            switch dynamicTypeSize {
            case ...DynamicTypeSize.large: 1
            case .xLarge: 1.08
            case .xxLarge: 1.16
            case .xxxLarge: 1.24
            default: 1.4
            }
        return size.factor * typeBoost
    }

    /// For the tests: the text size in force, read with the line of step text.
    private var fitState: String {
        "Step text line: size \(textSize.rawValue), scale \(factor(textSize))"
    }

    /// A step box's padding and the gap between its text and its ingredients, in the card's points.
    private static let boxPadding = DS.Space.m
    private static let boxGap = DS.Space.s

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in
                state = min(max(value.magnification, 1 / zoom), 3 / zoom)
            }
            .onEnded { value in
                zoom = min(max(zoom * value.magnification, 1), 3)
            }
    }

    // MARK: The card

    /// Whether each step's box lists its own ingredients: by step, and some step uses one.
    private var stepsHoldIngredients: Bool {
        layout == .byStep && groups.contains { $0.index > 0 && !$0.items.isEmpty }
    }

    /// The by-step list's groups, as Step by Step shows them.
    private var groups: [CookStepGroup] { CookStepGroups.shown(dish.stepGroups) }

    /// The steps whose boxes list their own ingredients.
    private var listedSteps: Set<Int> {
        guard layout == .byStep else { return [] }
        return Set(groups.filter { $0.index > 0 && !$0.items.isEmpty }.map(\.index))
    }

    @ViewBuilder
    private func card(_ plan: Plan, listed: Set<Int>) -> some View {
        if plan.beside {
            HStack(alignment: .top, spacing: plan.padding) {
                frontColumn(plan)
                grid(plan, listed: listed)
            }
            .padding(plan.padding)
        } else if plan.above {
            VStack(alignment: .leading, spacing: plan.padding) {
                if plan.fills {
                    frontColumn(plan)
                } else {
                    front()
                }
                grid(plan, listed: listed)
            }
            .padding(plan.padding)
        } else {
            // A phone on its side: the rest is in the top bar.
            grid(plan, listed: listed)
                .padding(plan.padding)
        }
    }

    /// The card's front in its own room: as tall as the grid beside it, or its share above it.
    /// It scrolls on its own when it's longer, and the steps stay put.
    private func frontColumn(_ plan: Plan) -> some View {
        ScrollView(.vertical) {
            front()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    frontHeight = $0
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: plan.frontWidth, height: max(plan.frontHeight, 1), alignment: .top)
        .simultaneousGesture(swipe(hideWhen: true))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.ingredients)
        .transition(.move(edge: .leading).combined(with: .opacity))
    }

    /// The card's front: the dish, its serves and time, the ingredient checklist, and My Notes.
    /// By step, each step's box lists its own, so the front keeps only what no step uses.
    private func front() -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xl) {
            CookHeader(dish: dish)
            if stepsHoldIngredients {
                if !dish.saveForLater.isEmpty {
                    CookSaveForLaterCard(notes: dish.saveForLater)
                }
                haveReady
            } else {
                // One list, like the front of the card. Each step's text names its amounts in bold.
                CookIngredientList(dish: dish, session: session, layout: .all)
            }
            if let instructions = dish.instructions {
                SafeTemperaturesFooter(instructions: instructions)
            }
            RecipeCardNotes(recipeID: dish.recipe.id)
        }
        // At its own height: laid out against the steps beside it, the branch lines under a
        // sauce's parts stretched to fill and spread its rows apart.
        .fixedSize(horizontal: false, vertical: true)
        // VoiceOver reads the ingredients, then the steps in order.
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(10_000)
    }

    /// The steps in rows, read across. On a screen the grid fills, every box is the same size and
    /// its content scrolls inside it when it's longer.
    private func grid(_ plan: Plan, listed: Set<Int>) -> some View {
        let cells = stepCells
        let rows = stride(from: 0, to: cells.count, by: plan.columns).map {
            Array(cells[$0..<min($0 + plan.columns, cells.count)])
        }
        // A step is as tall as its text needs; only one taller than the screen scrolls inside.
        let room: CGFloat? = plan.fills ? plan.gridHeight : nil
        return VStack(alignment: .leading, spacing: plan.spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: plan.spacing) {
                    ForEach(row) { cell in
                        stepBox(cell, width: plan.cell.width, room: room, listed: listed.contains(cell.index))
                    }
                }
                // Every box in a row is as tall as the tallest one.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: plan.gridWidth, alignment: .topLeading)
        // For the tests: one line of the steps' text, unseen, so its height on the screen says
        // how big the steps' letters are at the size picked.
        .background(alignment: .topLeading) {
            Text(verbatim: "Ag")
                .font(DS.Typography.body)
                .fixedSize()
                .foregroundStyle(.clear)
                .accessibilityHidden(true)
                .qaMarker(RecipeCardIDs.textLine, label: fitState, isShown: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.grid)
    }

    // MARK: A step

    private struct StepCell: Identifiable {
        let index: Int
        let imageURL: URL?
        let instruction: InstructionStep?
        let text: String
        var id: Int { index }
    }

    private var stepCells: [StepCell] {
        if let steps = dish.instructions?.steps, !steps.isEmpty {
            return steps.map { StepCell(index: $0.index, imageURL: $0.imageURL, instruction: $0, text: $0.text) }
        }
        return dish.recipe.steps.map {
            StepCell(index: $0.index, imageURL: $0.imageURL, instruction: nil, text: $0.text)
        }
    }

    /// Whether the step's text already says every amount its list has, so the list shows names.
    private func namesOnly(_ cell: StepCell) -> Bool {
        guard let step = cell.instruction, let group = groups.first(where: { $0.index == cell.index }) else {
            return false
        }
        return RecipeCardFit.textGivesEveryAmount(
            step.text, amounts: group.items.map { RecipeFormat.splitOrAmount($0.amountText).amount })
    }

    /// One step's box: its number, text, photo and own ingredients. On a screen the grid fills, the
    /// box is a fixed size and all of it scrolls on its own when it's longer (never shrunk to fit);
    /// a tap anywhere in it, padding and empty room included, picks the step, and a drag scrolls.
    private func stepBox(_ cell: StepCell, width: CGFloat, room: CGFloat?, listed: Bool) -> some View {
        let current = session.current(recipe: dish.recipe.id)
        let isCurrent = current == cell.index
        // By step, the box is split so a tap on an ingredient ticks it and doesn't also mark the
        // step; the number and the text still mark it, and the whole box opens a time's timer.
        let split = stepsHoldIngredients
        let inner = width - 2 * Self.boxPadding
        let content = VStack(alignment: .leading, spacing: Self.boxGap) {
            ownPart(cell, width: inner, split: split, isCurrent: isCurrent)
            if listed {
                ingredients(cell)
            }
        }
        .padding(Self.boxPadding)
        .frame(width: width, alignment: .topLeading)
        // Its own height, before the row stretches it, to tell a step taller than the screen.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { naturalHeights[cell.index] = $0 }
        // As tall as the row, so its empty room takes the tap too.
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .modifier(
            CookStepTap(
                index: cell.index, dish: dish, session: session, isCurrent: isCurrent,
                timerRequest: $timerRequest, timerLabel: timerLabel, startTimer: startTimer,
                opensTimers: true, marksStep: !split)
        )
        .background {
            // Split by step, only the step's text marked it, so a tap on the rest of the box
            // (its padding, or the room under a short step) did nothing (issue 25). The box's own
            // back marks it too; an ingredient or the text, in front, still takes its own tap.
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard split else { return }
                    withAnimation(.easeOut(duration: 0.2)) { session.tapStep(cell.index, recipe: dish.recipe.id) }
                }
        }
        let natural = naturalHeights[cell.index] ?? 0
        return Group {
            if let room, RecipeCardFit.needsInnerScroll(contentHeight: natural, room: room) {
                CardStepScroll(recipe: dish.recipe.id, step: cell.index) { content }
                    .frame(width: width, height: room)
            } else {
                content
            }
        }
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .fill(isCurrent ? DS.Colors.cardCurrent : DS.Colors.cardBox)
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.large))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .strokeBorder(
                    isCurrent ? DS.Colors.cardStepNumber : DS.Colors.cardHairline,
                    lineWidth: isCurrent ? 2 : 1
                )
                .allowsHitTesting(false)
        }
        // The other steps fade back. Less on the light paper, where 60% left their text gray
        // at under 4:1; dark keeps its 60%, still 6:1 on black.
        .opacity(current == nil || isCurrent ? 1 : (colorScheme == .light ? 0.75 : 0.6))
        .modifier(StepBoxElement(isCurrent: isCurrent, id: RecipeCardIDs.step(cell.index)))
    }

    /// The step's number, its text, and its photo beside the text, at their own height.
    @ViewBuilder
    private func ownPart(_ cell: StepCell, width: CGFloat, split: Bool, isCurrent: Bool) -> some View {
        let part = stepOwn(cell, width: width)
            .fixedSize(horizontal: false, vertical: true)
        if split {
            part
                .modifier(
                    CookStepTap(
                        index: cell.index, dish: dish, session: session, isCurrent: isCurrent,
                        timerRequest: $timerRequest, timerLabel: timerLabel, startTimer: startTimer,
                        opensTimers: false)
                )
                .accessibilityIdentifier(RecipeCardIDs.stepText(cell.index))
        } else {
            part
        }
    }

    private func stepOwn(_ cell: StepCell, width: CGFloat) -> some View {
        let photoWidth = width * RecipeCardFit.photoShare
        return HStack(alignment: .top, spacing: DS.Space.m) {
            // The number over the text, not beside it: a time in text set beside it reported its
            // place off by the number's width, so a tap there missed it (build 143's QA).
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(cell.index.formatted())
                    .font(DS.Typography.headline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(DS.Colors.onAccent)
                    .frame(minWidth: 28, minHeight: 28)
                    .background(Circle().fill(DS.Colors.cardStepNumber))
                    .accessibilityLabel(Text("Step \(cell.index)"))
                stepText(cell)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsPhotos, let url = cell.imageURL {
                RecipePhoto(url: url, aspectRatio: 4.0 / 3.0, pointWidth: photoWidth, cornerRadius: DS.Radius.medium)
                    .frame(width: photoWidth)
            }
        }
    }

    /// The step's own ingredients, two to a row, at their own height: the box scrolls.
    private func ingredients(_ cell: StepCell) -> some View {
        CookIngredientList(
            dish: dish, session: session, layout: .byStep, cardStep: cell.index, compact: true,
            namesOnly: namesOnly(cell)
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.stepIngredients(cell.index))
    }

    @ViewBuilder
    private func stepText(_ cell: StepCell) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let step = cell.instruction {
                InstructionStepText(step: step, showsTimers: true, listsInline: false)
                    .font(DS.Typography.body)
                    .opacity(step.leftOut ? 0.6 : 1)
                ForEach(step.notes) { note in
                    InstructionNoteLabel(note: note)
                }
            } else {
                CookTimerText.text(cell.text, step: cell.index)
                    .font(DS.Typography.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One step's box that scrolls on its own, and puts itself back where it was left: where the
/// cook scrolled it to is kept by recipe and step (`CardScrollMemory`), so picking another step,
/// the timers, Step by Step and back, or leaving the screen never send it to the top.
private struct CardStepScroll<Content: View>: View {
    let recipe: String
    let step: Int
    @ViewBuilder let content: Content

    @State private var position: ScrollPosition
    @State private var offset: CGFloat
    /// Whether there's more text below what's showing.
    @State private var more = false

    init(recipe: String, step: Int, @ViewBuilder content: () -> Content) {
        self.recipe = recipe
        self.step = step
        self.content = content()
        let saved = CardScrollMemory.shared.offset(recipe: recipe, step: step)
        _position = State(initialValue: ScrollPosition(y: saved))
        _offset = State(initialValue: saved)
    }

    var body: some View {
        ScrollView(.vertical) {
            content
        }
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentOffset.y
        } action: { _, new in
            offset = new
        }
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentSize.height - $0.containerSize.height - $0.contentOffset.y > 8
        } action: { _, new in
            more = new
        }
        // A fade and an arrow say there's more below.
        .overlay(alignment: .bottom) {
            if more {
                ZStack(alignment: .bottom) {
                    LinearGradient(
                        colors: [DS.Colors.cardBox.opacity(0), DS.Colors.cardBox], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "chevron.compact.down")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(DS.Colors.cardStepNumber)
                        .padding(.bottom, DS.Space.xs)
                }
                .frame(height: 56)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: more)
        // Kept when the scrolling stops, not as it goes, and never from the layout's first pass,
        // where the content isn't as tall as it will be and its offset reads as the top.
        .onScrollPhaseChange { _, phase in
            if phase == .idle { CardScrollMemory.shared.set(offset, recipe: recipe, step: step) }
        }
        // For the tests: where this box is scrolled to.
        .qaMarker(
            RecipeCardIDs.stepScroll(step), label: "Scrolled \(Int(offset.rounded()))", isShown: true, behind: true)
    }
}

/// A step's box as one element for VoiceOver and the tests, holding its parts, marked selected
/// when it's the step the cook is on. Its content scrolls inside it, so the box itself is the
/// element whose place on the screen is the box's, however long its text.
private struct StepBoxElement: ViewModifier {
    let isCurrent: Bool
    let id: String

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(id)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// The cook's own notes on the recipe card, when there are any: read here, changed in the same
/// editor as Step by Step, in a sheet, since typing into a card shrunk to fit the screen is fiddly.
struct RecipeCardNotes: View {
    let recipeID: String

    @Environment(RecipeLibrary.self) private var library
    @Environment(\.cookPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var text = ""
    @State private var edits = false

    var body: some View {
        // A stack, not a Group: a Group with nothing in it has nothing to run the load on, so a
        // note not yet loaded never would be.
        VStack(alignment: .leading, spacing: 0) {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("My Notes")
                            .font(DS.Typography.sectionTitle)
                            .foregroundStyle(palette.accent)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: DS.Space.s)
                        // The link style's own green, in the card's deeper green on its paper.
                        Button("Edit") { edits = true }
                            .buttonStyle(.plain)
                            .font(DS.Typography.link)
                            .foregroundStyle(palette.accent)
                            .frame(minHeight: DS.Size.tapTarget)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Edit My Notes")
                    }
                    Text(text)
                        .font(DS.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.notes(colorScheme), in: RoundedRectangle(cornerRadius: DS.Radius.medium))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(RecipeCardIDs.notes)
            }
        }
        .task(id: recipeID) {
            // Once more after a moment if it fails, as the screen may open before sign-in settles.
            for attempt in 0..<2 {
                if let note = try? await library.note(recipeID: recipeID) {
                    text = note.text
                    return
                }
                if attempt == 0 { try? await Task.sleep(for: .seconds(2)) }
            }
        }
        .sheet(isPresented: $edits) {
            NavigationStack {
                ScrollView {
                    CookNotesEditor(recipeID: recipeID) { text = $0 }
                        .padding(DS.Space.xl)
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { edits = false }
                    }
                }
            }
        }
    }
}

/// The recipe card's top bar on a phone on its side: the dish's name, serves and time on one
/// slim line, so the steps get the screen's height. A tap opens it to show Save Some for Later,
/// Have Ready, Cook To and My Notes over the steps, and another closes it.
struct RecipeCardTopBar: View {
    let dish: CookDish
    @Binding var isOpen: Bool
    /// The screen's bar buttons, on either side of the dish.
    var leading: AnyView? = nil
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: DS.Space.l) {
            if let leading {
                leading
                    .font(.title3)
                    .fixedSize()
            }
            toggle
            if let trailing {
                trailing
                    .font(.headline)
                    .fixedSize()
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            DS.Colors.cardBox
                .overlay(alignment: .bottom) { CardRule() }
                .ignoresSafeArea(edges: [.horizontal, .top])
        }
    }

    private var toggle: some View {
        Button {
            withAnimation(.snappy(duration: 0.25)) { isOpen.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                Text(dish.recipe.name)
                    .font(DS.Typography.headline)
                    .foregroundStyle(DS.Colors.cardText)
                    .lineLimit(1)
                if !facts.isEmpty {
                    Text(facts)
                        .font(DS.Typography.subheadline)
                        .foregroundStyle(DS.Colors.cardSecondaryText)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                Spacer(minLength: DS.Space.s)
                Label(isOpen ? "Less" : "More", systemImage: isOpen ? "chevron.up" : "chevron.down")
                    .labelStyle(.titleAndIcon)
                    .font(DS.Typography.subheadline.weight(.semibold))
                    .foregroundStyle(DS.Colors.cardStepNumber)
                    .fixedSize()
            }
            .padding(.vertical, DS.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text([dish.recipe.name, facts].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityHint(isOpen ? "Hides the dish’s details" : "Shows what to have ready, and your notes")
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
        .accessibilityIdentifier(RecipeCardIDs.topBar)
    }

    /// "Serves 4 · 35 min".
    private var facts: String {
        var parts: [String] = []
        if let servings = dish.servings { parts.append(MenuFormat.servings(servings)) }
        if let minutes = dish.recipe.displayMinutes { parts.append(RecipeFormat.minutes(minutes)) }
        return parts.joined(separator: " · ")
    }
}

/// A thin rule under the card's top bar and its details: warm tan on the paper in light, the
/// system's divider in dark, as it was.
private struct CardRule: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Divider().overlay(colorScheme == .light ? DS.Colors.cardHairline : .clear)
    }
}
