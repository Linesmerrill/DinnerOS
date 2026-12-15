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
    static let notes = "cook.recipeCard.notes"
    /// The side column's Have Ready list.
    static let haveReady = "cook.recipeCard.haveReady"
    /// On a phone on its side: the top bar, and what it opens to show.
    static let topBar = "cook.recipeCard.topBar"
    static let details = "cook.recipeCard.details"
    /// For the UI tests: whether the card's paper is light or dark ("Appearance: Light").
    static let paper = "cook.recipeCard.paper"
}

/// Every step on one screen, like the back of a meal-kit recipe card, with the ingredients beside
/// them like its front: made for an iPad on its stand, so several people can cook from it at
/// once. A pinch zooms in and a drag moves around.
///
/// The steps are a fixed grid, like a sheet of paper (build 143): 3 columns on anything on its
/// side, 2 on an upright iPad, read across, every box the same size and the whole grid on the
/// screen. One text size is picked so the longest step's text fits its box whole; a step's
/// ingredients sit under it in two columns and scroll on their own when they don't fit. An
/// upright phone gets one column of steps at their own heights, and the card scrolls.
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

    /// The card's scale to the screen: laid out `1 / scale` times the screen's size, then drawn
    /// at `scale`, so the grid fills the screen and the longest step's text just fits its box.
    @State private var scale: CGFloat = 0.8
    @State private var measured: CGFloat = 0
    @State private var passes = 0
    /// The scale Default fitted at, and the screen and settings it fitted for (`FitPlace`): the
    /// other text sizes are at least a step bigger or smaller than it (`RecipeCardFit.sizeRange`).
    @State private var defaultScale: CGFloat?
    @State private var defaultPlace: FitPlace?
    /// Fitting Default first, unseen, when the card opens at another size.
    @State private var fittingDefault = false
    /// Making room for a step's text that's too tall for its box: the steps' photos are left
    /// out, so the text gets the box's width.
    @State private var roomy = false
    /// Steps whose text needs more room still: their ingredients fold to one line of names to
    /// tick (`CookIngredientList.chips`), and the fold's height, in the card's points.
    @State private var folded: Set<Int> = []
    /// Steps whose text is too tall even then: the things a sentence adds run on in it ("Add
    /// penne, garlic and zucchini") instead of a list under it. A phone on its side needs it for
    /// a long step (build 145's QA, iPhone SE).
    @State private var inlined: Set<Int> = []
    @State private var chipHeights: [Int: CGFloat] = [:]
    /// The grid's last measurement, to aim the next guess.
    @State private var lastMeasure: RecipeCardFit.GridMeasure?
    /// The scale the steps were last laid out at, so a fit only reads measurements of that scale.
    @State private var measuredAt: CGFloat = 0
    /// Each step's own part (number, text and photo) and its ingredients, in the card's points.
    @State private var textHeights: [Int: CGFloat] = [:]
    @State private var listHeights: [Int: CGFloat] = [:]
    /// The side column's own height, in the card's points.
    @State private var frontHeight: CGFloat = 0
    /// Hidden until its first fit, so it doesn't open at the wrong size and jump.
    @State private var hasFit = false
    @GestureState private var pinch: CGFloat = 1
    /// On a phone on its side: whether the top bar is open to show the dish's details.
    @State private var showsDetails = false
    @State private var detailsHeight: CGFloat = 0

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
        // Shown anyway after a moment, should a fit never settle.
        .task {
            try? await Task.sleep(for: .seconds(2))
            hasFit = true
        }
    }

    // MARK: Where everything goes

    /// The card's layout on a screen at a scale, in the card's own points unless it says screen.
    private struct Plan {
        /// The steps are a fixed grid on the screen; otherwise they're at their own heights and
        /// the card scrolls (an upright phone).
        var fills: Bool
        var scale: CGFloat
        /// The smallest the steps' text may go to fit (`RecipeCardFit.textFloor`).
        var floor: CGFloat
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
        /// A box's height on the screen, and the grid's.
        var cellOnScreen: CGFloat
        var gridOnScreen: CGFloat
    }

    private func plan(screen: CGSize, slim: Bool) -> Plan {
        let fills = RecipeCardFit.gridFillsScreen(width: screen.width, height: screen.height)
        // An upright phone scrolls, so its text is the size picked, not fitted.
        let scale = fills ? self.scale : textSize.factor
        let beside = !slim && RecipeCardFit.ingredientsBeside(width: screen.width, height: screen.height)
        let above = !slim && !beside
        let steps = max(1, stepCells.count)
        let columns = RecipeCardFit.gridColumns(steps: steps, width: screen.width, height: screen.height)
        let rows = RecipeCardFit.gridRows(steps: steps, columns: columns)
        // The margins and gaps keep their size on the screen at any scale.
        let padding = DS.Space.l / scale
        let spacing = DS.Space.m / scale
        let width = screen.width / scale
        let inner = width - 2 * padding
        let share = RecipeCardFit.sideShare(stepsHoldIngredients: stepsHoldIngredients)
        let frontWidth = beside ? max(RecipeCardFit.ingredientsMinWidth, inner * share) : inner
        let gridWidth = beside ? inner - frontWidth - padding : inner
        // Upright, the dish and its list take what they need, up to 40% of the screen, and scroll.
        let frontRoom = above ? min(frontHeight, screen.height * 0.4 / scale) : 0
        var gridHeight = screen.height / scale - 2 * padding
        if above { gridHeight -= frontRoom + padding }
        let cell = RecipeCardFit.cellSize(
            area: CGSize(width: gridWidth, height: gridHeight), columns: columns, rows: rows, spacing: spacing)
        return Plan(
            fills: fills, scale: scale, floor: RecipeCardFit.textFloor(slim: slim), beside: beside, above: above,
            columns: columns, width: width,
            padding: padding, spacing: spacing, frontWidth: frontWidth,
            frontHeight: beside ? gridHeight : frontRoom, gridWidth: gridWidth, gridHeight: gridHeight,
            cell: cell, cellOnScreen: cell.height * scale, gridOnScreen: gridHeight * scale)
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
            let measure = gridMeasure(plan, listed: listed)
            let place = FitPlace(
                screen: screen, slim: slim, layout: layout, showsPhotos: showsPhotos,
                dynamicTypeSize: dynamicTypeSize, steps: stepCells.count)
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
            .opacity(hasFit || !plan.fills ? 1 : 0)
            // On the next turn, not in the update that measured it: a guess that changed the
            // layout and so the measure ran `onChange` again in the same frame, which SwiftUI
            // drops, and the fit stopped after one to three guesses wherever it was (build 143's
            // QA: Larger came out smaller after reopening, and All Together's side column ran
            // past the screen on a 13-inch iPad).
            .task(
                id: FitTrigger(
                    measure: measure, fittingDefault: fittingDefault, roomy: roomy, folded: folded, inlined: inlined)
            ) {
                refit(plan, measure: measure, place: place)
                // And again a little later, from the card as it's laid out by then: a change
                // whose new measurements came in the same turn as the step that made it was
                // never seen, and the fit stood still part way (Larger came back at Default's
                // size after reopening on an 11-inch iPad, build 144's QA).
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(200))
                    if Task.isCancelled { return }
                    let now = self.plan(screen: screen, slim: slim)
                    refit(now, measure: gridMeasure(now, listed: listedSteps), place: place)
                }
            }
            .onChange(of: screen) { restartFit(plan, measure: measure, place: place) }
            .onChange(of: textSize) { restartFit(plan, measure: measure, place: place) }
            .onChange(of: showsPhotos) { restartFit(plan, measure: measure, place: place) }
            .onChange(of: dynamicTypeSize) { restartFit(plan, measure: measure, place: place) }
            .onChange(of: layout) { restartFit(plan, measure: measure, place: place) }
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
        if !dish.ingredients.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(CookStepGroupTitle.text(0))
                    .font(DS.Typography.sectionTitle)
                    .foregroundStyle(DS.Colors.cardStepNumber)
                    .accessibilityAddTraits(.isHeader)
                CookIngredientList(dish: dish, session: session, layout: .byStep, gather: true)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(RecipeCardIDs.haveReady)
            }
        }
    }

    // MARK: Fitting

    /// The text size picked in the menu, a little larger again for a larger Dynamic Type size,
    /// since fitting the screen would otherwise undo it.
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

    /// Whether the steps show their photos: not when a step's text needs their room.
    private var stepPhotos: Bool { showsPhotos && !roomy }

    /// What a fit is for: the screen and the settings that change the layout, but not the text
    /// size. Default's scale is kept for one place.
    private struct FitPlace: Equatable {
        var screen: CGSize
        var slim: Bool
        var layout: CookIngredientLayout
        var showsPhotos: Bool
        var dynamicTypeSize: DynamicTypeSize
        var steps: Int
    }

    /// What starts the fit's next step: a new measurement, or a new phase of the same fit.
    private struct FitTrigger: Equatable {
        var measure: RecipeCardFit.GridMeasure
        var fittingDefault: Bool
        var roomy: Bool
        var folded: Set<Int>
        var inlined: Set<Int>
    }

    /// For the tests: where the fit is, read with the line of step text.
    private var fitState: String {
        "Step text line: scale \(scale), Default \(defaultScale ?? 0), size \(textSize.rawValue), "
            + "fitting Default \(fittingDefault), no photos \(roomy), folded \(folded.sorted()), "
            + "lists in the text \(inlined.sorted()), shown \(hasFit)"
    }

    /// A step box's padding and the gap between its text and its ingredients, in the card's points.
    private static let boxPadding = DS.Space.m
    private static let boxGap = DS.Space.s

    /// The tallest step's own part, with a row of its ingredients, and the tallest step whole,
    /// as last laid out. Beside the steps, the side column counts as a box as tall as the grid,
    /// so the card fits it too where it can.
    private func gridMeasure(_ plan: Plan, listed: Set<Int>) -> RecipeCardFit.GridMeasure {
        var text: CGFloat = 0
        var whole: CGFloat = 0
        for cell in stepCells {
            let own = 2 * Self.boxPadding + (textHeights[cell.index] ?? 0)
            guard listed.contains(cell.index) else {
                text = max(text, own)
                whole = max(whole, own)
                continue
            }
            if folded.contains(cell.index) {
                let chips = chipHeights[cell.index] ?? 0
                text = max(text, own + Self.boxGap + chips)
                whole = max(whole, own + Self.boxGap + chips)
                continue
            }
            let list = listHeights[cell.index] ?? 0
            text = max(text, own + Self.boxGap + min(list, RecipeCardFit.listReserve))
            whole = max(whole, own + Self.boxGap + list)
        }
        if plan.beside, plan.gridOnScreen > 0 {
            whole = max(whole, frontHeight * plan.cellOnScreen / plan.gridOnScreen)
        }
        return RecipeCardFit.GridMeasure(scale: measuredAt, text: text, whole: whole)
    }

    private func refit(_ plan: Plan, measure: RecipeCardFit.GridMeasure, place: FitPlace) {
        guard plan.fills else {
            hasFit = true
            return
        }
        // Another size is measured against Default's fit on the same screen: fit Default first
        // when there's none yet (opened at Larger, or turned). The card stays as it is meanwhile.
        if textSize != .standard, !fittingDefault, defaultPlace != place {
            fittingDefault = true
            passes = 0
            lastMeasure = nil
            if roomy || !folded.isEmpty || !inlined.isEmpty {
                // The photos and lists come back, so the steps are measured again first.
                roomy = false
                folded = []
                inlined = []
                return
            }
        }
        step(fittingDefault ? .standard : textSize, plan: plan, measure: measure, place: place)
    }

    /// One step of the fit for a text size. Each step either changes the scale or the layout, so
    /// the card is measured again and the fit goes on, or finishes: a change that alters nothing
    /// on the screen would never be measured, and the fit would stop where it was.
    private func step(
        _ size: RecipeCardTextSize, plan: Plan, measure: RecipeCardFit.GridMeasure, place: FitPlace
    ) {
        // Only a measurement at the scale it's at: one from before the last change says nothing.
        guard measure.text > 0, abs(measure.scale - scale) < 0.0001 else { return }
        let range = RecipeCardFit.sizeRange(
            size, defaultScale: defaultPlace == place ? defaultScale : nil, floor: plan.floor)
        let factor = factor(size)
        if passes >= 16
            || RecipeCardFit.isGridSettled(
                measure, cell: plan.cellOnScreen, factor: factor, floor: plan.floor, least: range.least,
                most: range.most)
        {
            finish(size, plan: plan, measure: measure, place: place)
            return
        }
        let next = RecipeCardFit.nextGridScale(
            measure, previous: lastMeasure, cell: plan.cellOnScreen, factor: factor, floor: plan.floor,
            least: range.least, most: range.most)
        lastMeasure = measure
        passes += 1
        if abs(next - scale) < 0.0001 {
            finish(size, plan: plan, measure: measure, place: place)
        } else {
            scale = next
        }
    }

    /// The fit is done at this scale. If the tallest step's text is still too tall for its box
    /// at the smallest this size may go, the steps' photos make room for it and it fits again,
    /// before the boxes grow (Larger, or a long step on a smaller iPad). Then Default's scale is
    /// kept, and the fit goes on to the size picked.
    private func finish(
        _ size: RecipeCardTextSize, plan: Plan, measure: RecipeCardFit.GridMeasure, place: FitPlace
    ) {
        if RecipeCardFit.textOverflows(measure, cell: plan.cellOnScreen) {
            // First the photos go, then the lists of the steps still too tall fold to one line;
            // either way the steps are measured again with what they'll show.
            if !roomy, stepPhotos, stepCells.contains(where: { $0.imageURL != nil }) {
                roomy = true
                passes = 0
                lastMeasure = nil
                return
            }
            let target = RecipeCardFit.target(available: plan.cellOnScreen)
            let tall = Set(
                stepCells.filter { cell in
                    listedSteps.contains(cell.index) && !folded.contains(cell.index)
                        && textNeed(cell, listed: listedSteps) * scale > target + 0.5
                }.map(\.index))
            if !tall.isEmpty {
                folded.formUnion(tall)
                passes = 0
                lastMeasure = nil
                return
            }
            // Last, before the boxes grow and the card scrolls: the lists in the steps still too
            // tall run on in their sentences.
            let still = Set(
                stepCells.filter { cell in
                    !inlined.contains(cell.index) && hasLists(cell)
                        && textNeed(cell, listed: listedSteps) * scale > target + 0.5
                }.map(\.index))
            if !still.isEmpty {
                inlined.formUnion(still)
                passes = 0
                lastMeasure = nil
                return
            }
        }
        if size == .standard {
            defaultScale = scale
            defaultPlace = place
        }
        if fittingDefault {
            // On to the size picked, from here: nothing on the screen changes, so it goes on now.
            fittingDefault = false
            passes = 0
            lastMeasure = nil
            step(textSize, plan: plan, measure: measure, place: place)
            return
        }
        hasFit = true
    }

    private func restartFit(_ plan: Plan, measure: RecipeCardFit.GridMeasure, place: FitPlace) {
        passes = 0
        lastMeasure = nil
        fittingDefault = false
        // With the photos and lists back, the steps are measured again before the fit goes on.
        if roomy || !folded.isEmpty || !inlined.isEmpty {
            roomy = false
            folded = []
            inlined = []
            return
        }
        refit(plan, measure: measure, place: place)
    }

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

    /// The steps in rows, read across (1, 2, 3, then 4, 5, 6 under them). On a screen the grid
    /// fills, every box is the same size; the tallest step's text sets the scale so it fits.
    private func grid(_ plan: Plan, listed: Set<Int>) -> some View {
        let cells = stepCells
        let rows = stride(from: 0, to: cells.count, by: plan.columns).map {
            Array(cells[$0..<min($0 + plan.columns, cells.count)])
        }
        let tallest = stepCells.map { textNeed($0, listed: listed) }.max() ?? 0
        let height: CGFloat? =
            plan.fills ? RecipeCardFit.cellHeight(fitted: plan.cell.height, tallestText: tallest) : nil
        return VStack(alignment: .leading, spacing: plan.spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: plan.spacing) {
                    ForEach(row) { cell in
                        stepBox(cell, width: plan.cell.width, height: height, listed: listed.contains(cell.index))
                    }
                }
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
        // Its width changes with every new scale, so every pass is read, even one where no step's
        // height changed. The scale is read as the action runs: a value kept from when the view was
        // first made stayed the first scale, and the fit stopped after one guess.
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: { _ in
            measuredAt = scale
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.grid)
    }

    /// The room a step's own part needs in its box, with a row of its ingredients.
    private func textNeed(_ cell: StepCell, listed: Set<Int>) -> CGFloat {
        let own = 2 * Self.boxPadding + (textHeights[cell.index] ?? 0)
        guard listed.contains(cell.index) else { return own }
        if folded.contains(cell.index) { return own + Self.boxGap + (chipHeights[cell.index] ?? 0) }
        return own + Self.boxGap + min(listHeights[cell.index] ?? 0, RecipeCardFit.listReserve)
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

    /// Whether the step's text has a list under a sentence, which can run on in it instead.
    private func hasLists(_ cell: StepCell) -> Bool {
        guard let step = cell.instruction else { return false }
        return InstructionStepText.hasLists(step)
    }

    /// Whether the step's text already says every amount its list has, so the list shows names.
    private func namesOnly(_ cell: StepCell) -> Bool {
        guard let step = cell.instruction, let group = groups.first(where: { $0.index == cell.index }) else {
            return false
        }
        return RecipeCardFit.textGivesEveryAmount(
            step.text, amounts: group.items.map { RecipeFormat.splitOrAmount($0.amountText).amount })
    }

    /// One step's box: its number, text and photo, which never scroll or get cut, then its own
    /// ingredients in what's left, which scroll on their own when they're longer.
    private func stepBox(_ cell: StepCell, width: CGFloat, height: CGFloat?, listed: Bool) -> some View {
        let current = session.current(recipe: dish.recipe.id)
        let isCurrent = current == cell.index
        // By step, the box is split so a tap on an ingredient ticks it and doesn't also mark the
        // step; the number and the text still mark it, and the whole box opens a time's timer.
        let split = stepsHoldIngredients
        let inner = width - 2 * Self.boxPadding
        return VStack(alignment: .leading, spacing: Self.boxGap) {
            ownPart(cell, width: inner, split: split, isCurrent: isCurrent)
            if listed {
                ingredients(cell, height: height)
            }
        }
        .padding(Self.boxPadding)
        .frame(width: width, height: height, alignment: .topLeading)
        .modifier(
            CookStepTap(
                index: cell.index, dish: dish, session: session, isCurrent: isCurrent,
                timerRequest: $timerRequest, timerLabel: timerLabel, startTimer: startTimer,
                opensTimers: true, marksStep: !split)
        )
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .fill(isCurrent ? DS.Colors.cardCurrent : DS.Colors.cardBox)
                // Split by step, only the step's text marked it, so a tap on the rest of the box
                // (its padding, or the room under a short step) did nothing: the steps with long
                // text answered everywhere and the short ones nearly nowhere. The box's own back
                // marks it too; an ingredient or the text, in front, still takes its own tap.
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.large))
                .onTapGesture {
                    guard split else { return }
                    withAnimation(.easeOut(duration: 0.2)) { session.tapStep(cell.index, recipe: dish.recipe.id) }
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .strokeBorder(
                    isCurrent ? DS.Colors.cardStepNumber : DS.Colors.cardHairline, lineWidth: isCurrent ? 2 : 1)
        }
        // The other steps fade back. Less on the light paper, where 60% left their text gray
        // at under 4:1; dark keeps its 60%, still 6:1 on black.
        .opacity(current == nil || isCurrent ? 1 : (colorScheme == .light ? 0.75 : 0.6))
        .modifier(StepBoxElement(split: split, id: RecipeCardIDs.step(cell.index)))
    }

    /// The step's number, its text, and its photo beside the text, at their own height.
    @ViewBuilder
    private func ownPart(_ cell: StepCell, width: CGFloat, split: Bool, isCurrent: Bool) -> some View {
        let part = stepOwn(cell, width: width)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                textHeights[cell.index] = $0
            }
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
            if stepPhotos, let url = cell.imageURL {
                RecipePhoto(url: url, aspectRatio: 4.0 / 3.0, pointWidth: photoWidth, cornerRadius: DS.Radius.medium)
                    .frame(width: photoWidth)
            }
        }
    }

    /// The step's own ingredients, two to a row. In a box of fixed height they get what the
    /// step's text leaves, and scroll with a fade at the bottom when there's more.
    @ViewBuilder
    private func ingredients(_ cell: StepCell, height: CGFloat?) -> some View {
        if folded.contains(cell.index) {
            CookIngredientList(
                dish: dish, session: session, layout: .byStep, cardStep: cell.index, chips: true
            )
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                chipHeights[cell.index] = $0
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(RecipeCardIDs.stepIngredients(cell.index))
        } else {
            fullIngredients(cell, height: height)
        }
    }

    @ViewBuilder
    private func fullIngredients(_ cell: StepCell, height: CGFloat?) -> some View {
        let list = CookIngredientList(
            dish: dish, session: session, layout: .byStep, cardStep: cell.index, compact: true,
            namesOnly: namesOnly(cell)
        )
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            listHeights[cell.index] = $0
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.stepIngredients(cell.index))
        if let height {
            let room = height - 2 * Self.boxPadding - (textHeights[cell.index] ?? 0) - Self.boxGap
            let more = (listHeights[cell.index] ?? 0) > room + 0.5
            let fade: CGFloat = 20
            ScrollView(.vertical) {
                list.padding(.bottom, more ? fade : 0)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(more ? .automatic : .hidden)
            .frame(maxHeight: .infinity, alignment: .top)
            .mask {
                VStack(spacing: 0) {
                    Rectangle()
                    if more {
                        LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: fade)
                    }
                }
            }
        } else {
            list
        }
    }

    @ViewBuilder
    private func stepText(_ cell: StepCell) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let step = cell.instruction {
                InstructionStepText(step: step, showsTimers: true, listsInline: inlined.contains(cell.index))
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

/// A step's box as one element for VoiceOver and the tests. Split around its ingredients, it
/// holds its parts; otherwise `CookStepTap` already made it one, and wrapping it again lost the
/// times in its text.
private struct StepBoxElement: ViewModifier {
    let split: Bool
    let id: String

    func body(content: Content) -> some View {
        if split {
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(id)
        } else {
            content.accessibilityIdentifier(id)
        }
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
