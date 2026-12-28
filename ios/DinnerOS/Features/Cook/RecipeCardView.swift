import SwiftUI

/// For the UI tests: the recipe card and its parts.
enum RecipeCardIDs {
    static let card = "cook.recipeCard"
    /// The front: the steps and the side panel. Its grid is only the steps.
    static let front = "cook.recipeCard.front"
    static let grid = "cook.recipeCard.grid"
    /// The front's tip, tools and pantry staples.
    static let panel = "cook.recipeCard.panel"
    /// The back: the ingredients.
    static let back = "cook.recipeCard.back"
    /// The button that turns the card over.
    static let flip = "cook.recipeCard.flip"
    /// One line of a step's text as the card draws it, unseen: how tall its letters are.
    static let textLine = "cook.recipeCard.textLine"
    static func step(_ index: Int) -> String { "cook.recipeCard.step.\(index)" }
    /// A step's title bar: "1 Prep".
    static func stepTitle(_ index: Int) -> String { "cook.recipeCard.step.\(index).title" }
    static func stepText(_ index: Int) -> String { "cook.recipeCard.step.\(index).text" }
    static func stepPhoto(_ index: Int) -> String { "cook.recipeCard.step.\(index).photo" }
    /// How far a step that's too long for its box is scrolled ("Scrolled 120"); missing when the
    /// step fits.
    static func stepScroll(_ index: Int) -> String { "cook.recipeCard.step.\(index).scroll" }
    static let notes = "cook.recipeCard.notes"
    /// On a phone on its side: the top bar.
    static let topBar = "cook.recipeCard.topBar"
    /// Whether the card's paper is light or dark ("Appearance: Light").
    static let paper = "cook.recipeCard.paper"
    /// How far down the side that's showing is scrolled ("Scrolled 240").
    static let pageScroll = "cook.recipeCard.pageScroll"
}

/// The recipe as a printed recipe card (issue 33). The front has every step at once in a fixed,
/// even grid by how many there are, each with its photo, a green title and short bullets, and a
/// narrow panel with a tip, the tools and the pantry staples. The back has the ingredients to tick.
/// A swipe or the Ingredients button turns it over.
///
/// All the steps' text is one size: the one picked in the menu, or as much smaller as the longest
/// step needs to fit its box (`RecipeCardFit.fit`). Only a step too long at the smallest size
/// scrolls, in its own box. A pinch zooms in and a drag moves around. An upright phone has no room
/// for a grid, so its steps are one column that scrolls.
///
/// It uses the cooking screen's own pieces: the checklist, the step text with its bold amounts
/// and timers, and the same tap to mark the step you're on.
struct RecipeCardView: View {
    let dish: CookDish
    let session: CookSession
    /// How the back lists the ingredients: by step, or all together.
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The steps' text scale and photo height that fit this screen; `nil` until measured.
    @State private var fit: RecipeCardFit.Fit?
    /// The height of the side that scrolls, in its own points.
    @State private var measured: CGFloat = 0
    /// The strip over the steps on an upright iPad, in its own points.
    @State private var stripHeight: CGFloat = 0
    @GestureState private var pinch: CGFloat = 1

    private var recipeID: String { dish.recipe.id }
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var showsBack: Bool { CardScrollMemory.shared.showsBack(recipe: recipeID) }

    var body: some View {
        GeometryReader { outer in
            let slim = RecipeCardFit.slimTopBar(
                isPhone: isPhone, width: outer.size.width, height: outer.size.height)
            VStack(spacing: 0) {
                if slim {
                    RecipeCardTopBar(dish: dish, leading: barLeading, trailing: barTrailing)
                        .zIndex(1)
                }
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        if showsBack {
                            back(geometry.size, slim: slim)
                                .transition(turn)
                        } else {
                            front(geometry.size, slim: slim)
                                .transition(turn)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(swipe)
                    .simultaneousGesture(magnify)
                }
                .overlay { floating }
            }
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

    // MARK: Turning it over

    /// The card turns on its upright middle: the side leaving goes edge-on, then the other comes in.
    private var turn: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: CardTurn(angle: 90), identity: CardTurn(angle: 0))
                .animation(.easeOut(duration: 0.2).delay(0.2)),
            removal: .modifier(active: CardTurn(angle: -90), identity: CardTurn(angle: 0))
                .animation(.easeIn(duration: 0.2)))
    }

    /// A swipe either way turns the card over, as there are only two sides. Not while it's zoomed
    /// in, when a drag moves around.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let across = value.translation.width, down = value.translation.height
                guard zoom == 1, pinch == 1, abs(across) > 60, abs(across) > abs(down) * 1.5 else { return }
                RecipeCardView.flip(recipeID)
            }
    }

    static func flip(_ recipe: String) {
        withAnimation(.easeInOut(duration: 0.4)) { CardScrollMemory.shared.flip(recipe: recipe) }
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

    // MARK: Text size

    /// The biggest the text gets: the size picked in the menu, a little larger again for a larger
    /// Dynamic Type size.
    private var most: CGFloat {
        let typeBoost: CGFloat =
            switch dynamicTypeSize {
            case ...DynamicTypeSize.large: 1
            case .xLarge: 1.08
            case .xxLarge: 1.16
            case .xxxLarge: 1.24
            default: 1.4
            }
        return textSize.factor * typeBoost
    }

    // MARK: The front

    private static let gap = DS.Space.m

    @ViewBuilder
    private func front(_ screen: CGSize, slim: Bool) -> some View {
        Group {
            if RecipeCardFit.gridFillsScreen(width: screen.width, height: screen.height) {
                sheet(screen, slim: slim)
            } else {
                column(screen)
            }
        }
        // The card has its own text sizes, which already grow with the device's (`most`).
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.front)
    }

    /// Every step at once, beside the side panel, or under it on an upright iPad.
    private func sheet(_ screen: CGSize, slim: Bool) -> some View {
        let wide = screen.width > screen.height
        let margin = slim ? DS.Space.s : Self.gap
        let gap = slim ? DS.Space.s : Self.gap
        let area = CGSize(width: screen.width - 2 * margin, height: screen.height - 2 * margin)
        let scale = fit?.scale ?? most
        // The panel's text is the steps' size, but never so big that the panel crowds them out.
        let panelScale = min(scale, 1.2)
        let panelWidth =
            !hasPanel(slim: slim) ? 0 : (wide ? min(area.width * RecipeCardFit.panelShare, 320) : area.width)
        let strip = wide || panelWidth == 0 ? 0 : min(stripHeight * panelScale, area.height * 0.2)
        let gridArea = CGSize(
            width: wide && panelWidth > 0 ? area.width - panelWidth - gap : area.width,
            height: strip > 0 ? area.height - strip - gap : area.height)
        let cells = stepCells
        let plan = RecipeCardFit.plan(
            steps: cells.count, wide: wide, hasPanel: panelWidth > 0, area: area, panelWidth: panelWidth, gap: gap)
        let inGrid = plan.panelInGrid
        let columns = plan.columns
        // The panel is a box of the grid: the whole width is the grid's.
        let fullArea = inGrid ? CGSize(width: area.width, height: area.height) : gridArea
        let rows = RecipeCardFit.gridRows(steps: cells.count + (inGrid ? 1 : 0), columns: columns)
        let cell = RecipeCardFit.cellSize(area: fullArea, columns: columns, rows: rows, spacing: gap)
        let shown = zoom * pinch
        return CardPageScroll(page: recipeID, zoom: zoom) {
            (wide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: gap))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: gap))) {
                    if panelWidth > 0 && !inGrid {
                        panel(
                            slim: slim, wide: wide, scale: panelScale, width: panelWidth,
                            height: wide ? area.height : strip)
                    }
                    grid(
                        cells, columns: columns, cell: cell, gap: gap,
                        leading: inGrid
                            ? AnyView(
                                panel(slim: slim, wide: true, scale: panelScale, width: cell.width, height: cell.height)
                            ) : nil)
                }
                .padding(margin)
                .frame(width: screen.width, height: screen.height, alignment: .topLeading)
                .scaleEffect(shown, anchor: .topLeading)
                .frame(width: screen.width * shown, height: screen.height * shown, alignment: .topLeading)
        }
        // Another dish starts at its own place, not this one's.
        .id(recipeID)
        .scrollIndicators(zoom > 1 ? .automatic : .hidden)
        .background(alignment: .topLeading) {
            ruler(cells, cell: cell, shares: showsPhotos ? RecipeCardFit.photoShares(rows: rows, size: textSize) : [0])
        }
        // Unseen for the moment it takes to measure, so the text never jumps.
        .opacity(fit == nil ? 0 : 1)
    }

    /// Measures every step's title and text, unseen, and keeps the fit.
    private func ruler(_ cells: [StepCell], cell: CGSize, shares: [CGFloat]) -> some View {
        CardFitRuler(
            cell: cell, photos: cells.map { showsPhotos && $0.imageURL != nil }, shares: shares, most: most,
            floor: RecipeCardFit.floor(isPhone: isPhone)
        ) {
            ForEach(cells) { step in
                VStack(spacing: 0) {
                    titleBar(step)
                    bullets(step)
                }
            }
        }
        .hidden()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onGeometryChange(for: RecipeCardFit.Fit.self) {
            CardFitRuler.fit(from: $0.size)
        } action: {
            fit = $0
        }
    }

    /// The steps read across, every box the same size. What's left of the last row shows the dish.
    private func grid(
        _ cells: [StepCell], columns: Int, cell: CGSize, gap: CGFloat, leading: AnyView? = nil
    ) -> some View {
        // With the panel in the first box, the first row has one step fewer.
        var rows: [[StepCell]] = []
        var next = 0
        while next < cells.count {
            let room = columns - (rows.isEmpty && leading != nil ? 1 : 0)
            rows.append(Array(cells[next..<min(next + max(room, 1), cells.count)]))
            next += max(room, 1)
        }
        return VStack(alignment: .leading, spacing: gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                let first = row.first?.id == cells.first?.id
                let used = row.count + (first && leading != nil ? 1 : 0)
                HStack(alignment: .top, spacing: gap) {
                    if first, let leading { leading }
                    ForEach(row) { step in
                        stepBox(step, size: cell)
                    }
                    if used < columns, showsPhotos, let url = dish.recipe.imageURL {
                        let left = CGFloat(columns - used)
                        let width = cell.width * left + gap * (left - 1)
                        RecipePhoto(
                            url: url, aspectRatio: width / cell.height, pointWidth: width, cornerRadius: DS.Radius.large
                        )
                        .frame(width: width, height: cell.height)
                        // Wider than its box, it covered the step beside it: a time there did
                        // nothing when tapped.
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
        }
        .background(alignment: .topLeading) { textLine(fit?.scale ?? most) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.grid)
    }

    /// An upright phone: the panel, then the steps one under another at their own heights.
    private func column(_ screen: CGSize) -> some View {
        let scale = most
        let width = screen.width - 2 * DS.Space.l
        let shown = zoom * pinch
        return CardPageScroll(page: recipeID, zoom: zoom) {
            VStack(alignment: .leading, spacing: Self.gap) {
                if hasPanel(slim: false) {
                    panel(slim: false, wide: true, scale: scale, width: width, height: nil)
                }
                VStack(alignment: .leading, spacing: Self.gap) {
                    ForEach(stepCells) { step in
                        stepBox(step, size: CGSize(width: width, height: 0))
                    }
                }
                .background(alignment: .topLeading) { textLine(scale) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(RecipeCardIDs.grid)
            }
            .padding(DS.Space.l)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                measured = $0
            }
            .scaleEffect(shown, anchor: .topLeading)
            .frame(width: screen.width * shown, height: max(measured * shown, 1), alignment: .topLeading)
        }
        .id(recipeID)
    }

    /// For the tests: one line of the steps' text, unseen, so its height on the screen says how big
    /// the steps' letters are.
    private func textLine(_ scale: CGFloat) -> some View {
        Text(verbatim: "Ag")
            .font(DS.Typography.body)
            .fixedSize()
            .foregroundStyle(.clear)
            .accessibilityHidden(true)
            .qaMarker(
                RecipeCardIDs.textLine,
                label: "Step text line: size \(textSize.rawValue), scale \(Double((scale * 1000).rounded() / 1000))",
                isShown: true
            )
            .scaleEffect(scale, anchor: .topLeading)
    }

    // MARK: The side panel

    /// A phone's slim top bar already names the dish.
    private func hasPanel(slim: Bool) -> Bool { !slim || !(dish.instructions?.card.isEmpty ?? true) }

    /// The dish, a tip, the tools to get out and the pantry staples: down the side, or across the
    /// top of an upright iPad. It scrolls when it's longer than its room.
    private func panel(slim: Bool, wide: Bool, scale: CGFloat, width: CGFloat, height: CGFloat?) -> some View {
        let content = RecipeCardPanel(dish: dish, showsDish: !slim, across: !wide)
            .frame(width: width / scale, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if let height {
                ScrollView(.vertical) {
                    content
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            stripHeight = $0
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .frame(width: width / scale, height: max(height, 1) / scale, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: width, height: max(height, 1), alignment: .topLeading)
            } else {
                ScaledToOwnHeight(scale: scale, width: width) { content }
            }
        }
        .background(DS.Colors.cardPanel, in: .rect(cornerRadius: DS.Radius.large))
        .clipShape(.rect(cornerRadius: DS.Radius.large))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.panel)
        .accessibilitySortPriority(10_000)
    }

    // MARK: A step

    private struct StepCell: Identifiable {
        let index: Int
        let title: String
        let imageURL: URL?
        let instruction: InstructionStep?
        let text: String
        var id: Int { index }
    }

    private var stepCells: [StepCell] {
        if let steps = dish.instructions?.steps, !steps.isEmpty {
            return steps.map {
                StepCell(index: $0.index, title: $0.title, imageURL: $0.imageURL, instruction: $0, text: $0.text)
            }
        }
        return dish.recipe.steps.map {
            StepCell(index: $0.index, title: "", imageURL: $0.imageURL, instruction: nil, text: $0.text)
        }
    }

    /// One step's box: its photo, its green title and its bullets. A height of 0 is as tall as it
    /// needs. A tap anywhere in it picks the step, and a time in it opens a timer.
    private func stepBox(_ cell: StepCell, size: CGSize) -> some View {
        let current = session.current(recipe: recipeID)
        let isCurrent = current == cell.index
        let fill = isCurrent ? DS.Colors.cardCurrent : DS.Colors.cardBox
        let grows = size.height == 0
        let scale = grows ? most : (fit?.scale ?? most)
        let isBare = !grows && fit?.bare.contains(cell.index - 1) == true
        let photo = showsPhotos && !isBare ? cell.imageURL : nil
        let photoHeight = grows ? size.width * 0.5 : size.height * (fit?.photoShare ?? 0.42)
        let textHeight = size.height - (photo == nil ? 0 : photoHeight)
        return VStack(spacing: 0) {
            if let photo, photoHeight > 1 {
                RecipePhoto(url: photo, aspectRatio: size.width / photoHeight, pointWidth: size.width, cornerRadius: 0)
                    .frame(width: size.width, height: photoHeight)
                    // Its cut-off edges would take the taps of what they lie over.
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .qaMarker(RecipeCardIDs.stepPhoto(cell.index), label: "Photo", isShown: true)
            }
            if grows {
                ScaledToOwnHeight(scale: scale, width: size.width) {
                    VStack(spacing: 0) {
                        titleBar(cell)
                        bullets(cell)
                    }
                    .frame(width: size.width / scale)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(spacing: 0) {
                    titleBar(cell)
                    CardStepScroll(recipe: recipeID, step: cell.index, fill: fill) { bullets(cell) }
                }
                .frame(width: size.width / scale, height: max(textHeight, 1) / scale, alignment: .top)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: size.width, height: max(textHeight, 1), alignment: .topLeading)
            }
        }
        .contentShape(Rectangle())
        .modifier(
            CookStepTap(
                index: cell.index, dish: dish, session: session, isCurrent: isCurrent, timerRequest: $timerRequest,
                timerLabel: timerLabel, startTimer: startTimer, opensTimers: false)
        )
        .modifier(
            CookStepTap(
                index: cell.index, dish: dish, session: session, isCurrent: isCurrent, timerRequest: $timerRequest,
                timerLabel: timerLabel, startTimer: startTimer, marksStep: false)
        )
        .background(fill)
        .clipShape(.rect(cornerRadius: DS.Radius.large))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .strokeBorder(
                    isCurrent ? DS.Colors.cardStepNumber : DS.Colors.cardHairline, lineWidth: isCurrent ? 2 : 1
                )
                .allowsHitTesting(false)
        }
        // The other steps fade back. Less on the light paper, where 60% left their text gray
        // at under 4:1; dark keeps its 60%, still 6:1 on black.
        .opacity(current == nil || isCurrent ? 1 : (colorScheme == .light ? 0.75 : 0.6))
        .modifier(StepBoxElement(isCurrent: isCurrent, id: RecipeCardIDs.step(cell.index)))
    }

    /// The step's green bar: "1 PREP".
    private func titleBar(_ cell: StepCell) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Text(cell.index.formatted())
                .monospacedDigit()
            Text(cell.title)
                .textCase(.uppercase)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .font(DS.Typography.headline.weight(.bold))
        .foregroundStyle(DS.Colors.onAccent)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.xs)
        .background(DS.Colors.cardStepNumber)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cell.title.isEmpty ? Text("Step \(cell.index)") : Text("Step \(cell.index), \(cell.title)"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(RecipeCardIDs.stepTitle(cell.index))
    }

    private func bullets(_ cell: StepCell) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if let step = cell.instruction {
                InstructionStepText(step: step, showsTimers: true, bulleted: true)
                    .opacity(step.leftOut ? 0.6 : 1)
                ForEach(step.notes) { note in
                    InstructionNoteLabel(note: note)
                }
            } else {
                CookTimerText.text(cell.text, step: cell.index, glyph: CookTimerText.cardGlyph)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(DS.Typography.body)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.stepText(cell.index))
    }

    // MARK: The back

    /// The ingredients to tick, with how hot to cook the meat and the cook's own notes.
    private func back(_ screen: CGSize, slim: Bool) -> some View {
        let scale = most
        let margin = DS.Space.xl
        let width = screen.width - 2 * margin
        // A wide screen has the dish and the notes down the side, as the front has its panel.
        let aside = screen.width > screen.height && screen.width >= 1000 && scale < 1.5
        let side = aside ? width * 0.28 : 0
        let listWidth = aside ? width - side - margin : width
        let columns = RecipeCardFit.ingredientColumns(width: listWidth, scale: scale)
        let shown = scale * zoom * pinch
        return CardPageScroll(page: recipeID + "|back", zoom: zoom) {
            (aside
                ? AnyLayout(HStackLayout(alignment: .top, spacing: margin / scale))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xl))) {
                    if aside {
                        VStack(alignment: .leading, spacing: DS.Space.xl) {
                            CookHeader(dish: dish)
                            backNotes
                        }
                        .frame(width: side / scale, alignment: .topLeading)
                    } else if !slim {
                        CookHeader(dish: dish)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        CookIngredientList.title(palette: .card)
                        HStack(alignment: .top, spacing: margin / scale) {
                            ForEach(0..<columns, id: \.self) { column in
                                CookIngredientList(
                                    dish: dish, session: session, layout: layout, titled: false, column: column,
                                    columns: columns
                                )
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        }
                    }
                    if !aside { backNotes }
                }
                .padding(margin / scale)
                .frame(width: screen.width / scale, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    measured = $0
                }
                .scaleEffect(shown, anchor: .topLeading)
                .frame(width: screen.width * zoom * pinch, height: max(measured * shown, 1), alignment: .topLeading)
        }
        .id(recipeID)
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.back)
    }

    @ViewBuilder
    private var backNotes: some View {
        if let instructions = dish.instructions {
            SafeTemperaturesFooter(instructions: instructions)
        }
        RecipeCardNotes(recipeID: recipeID)
    }
}

/// The card part way through its turn.
private struct CardTurn: ViewModifier {
    let angle: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
            .opacity(abs(angle) >= 90 ? 0 : 1)
    }
}

/// Finds the text scale and photo height that fit every step's box (`RecipeCardFit.fit`) by
/// measuring the steps themselves, laid out unseen. Its own size says what it found: its width is
/// the scale times 1,000, and its height the photo's share in hundredths, plus 100 for each bit of
/// the steps without a photo.
private struct CardFitRuler: Layout {
    let cell: CGSize
    let photos: [Bool]
    let shares: [CGFloat]
    let most: CGFloat
    let floor: CGFloat

    static func fit(from size: CGSize) -> RecipeCardFit.Fit {
        let height = Int(size.height.rounded())
        return RecipeCardFit.Fit(
            scale: max(size.width, 1) / 1000, photoShare: CGFloat(height % 100) / 100,
            bare: Set((0..<16).filter { height / 100 & (1 << $0) != 0 }))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == photos.count else { return CGSize(width: most * 1000, height: 42) }
        let fit = RecipeCardFit.fit(cell: cell, photos: photos, shares: shares, most: most, floor: floor) { i, width in
            subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let bare = fit.bare.filter { $0 < 16 }.reduce(0) { $0 | 1 << $1 }
        return CGSize(width: fit.scale * 1000, height: (fit.photoShare * 100).rounded() + CGFloat(bare) * 100)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(width: cell.width, height: nil))
        }
    }
}

/// Content drawn at a scale that takes the height it needs there.
private struct ScaledToOwnHeight<Content: View>: View {
    let scale: CGFloat
    let width: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        content
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                height = $0
            }
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: width, height: max(height * scale, 1), alignment: .topLeading)
    }
}

/// What a printed card has beside its steps: the dish, a tip, the tools to get out, and the pantry
/// staples with their amounts. The server picks them (`InstructionCard`).
struct RecipeCardPanel: View {
    let dish: CookDish
    var showsDish = true
    /// Side by side across the top of the card, instead of one under another.
    var across = false

    private var card: InstructionCard { dish.instructions?.card ?? InstructionCard() }

    var body: some View {
        (across
            ? AnyLayout(HStackLayout(alignment: .top, spacing: DS.Space.l))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.l))) {
                if showsDish { name }
                if !card.tip.isEmpty {
                    part("Tip") {
                        Text(card.tip)
                    }
                }
                if !card.tools.isEmpty {
                    part("Tools") {
                        if across {
                            Text(card.tools.formatted(.list(type: .and, width: .narrow)))
                        } else {
                            ForEach(card.tools, id: \.self) { Text($0) }
                        }
                    }
                }
                if !card.staples.isEmpty {
                    part("Pantry Staples") {
                        ForEach(card.staples) { staple in
                            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                                Text(RecipeFormat.displayName(staple.name))
                                Spacer(minLength: 0)
                                Text(RecipeFormat.unbrokenAmount(staple.amountText))
                                    .fontWeight(.semibold)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .font(DS.Typography.subheadline)
            .padding(DS.Space.m)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(RecipeFormat.unbrokenTitle(dish.recipe.name))
                .font(DS.Typography.title)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(dish.recipe.name))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(CookHeaderIDs.title)
            VStack(alignment: .leading, spacing: 0) {
                if let servings = dish.servings { Text(MenuFormat.servings(servings)) }
                if let minutes = dish.recipe.displayMinutes { Text(RecipeFormat.minutes(minutes)) }
            }
            .foregroundStyle(DS.Colors.cardSecondaryText)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(CookHeaderIDs.facts)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func part(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(title)
                .font(DS.Typography.headline)
                .foregroundStyle(DS.Colors.cardStepNumber)
                .accessibilityAddTraits(.isHeader)
            content()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A side of the card, which puts itself back where the cook left it: kept by recipe and side
/// (`CardScrollMemory`), so turning the card over, Step by Step and back, another dish, or leaving
/// the cooking screen and returning never send it to the top.
private struct CardPageScroll<Content: View>: View {
    /// The recipe and the side, which its place is kept by.
    let page: String
    let zoom: CGFloat
    @ViewBuilder let content: Content

    @State private var position = ScrollPosition(edge: .top)
    /// The place to go back to, until the page is tall enough to go there: its height is only
    /// known after its first layout.
    @State private var waiting: CGFloat?
    @State private var moving = false
    /// How far down the page is, at a zoom of 1.
    @State private var offset: CGFloat = 0

    init(page: String, zoom: CGFloat, @ViewBuilder content: () -> Content) {
        self.page = page
        self.zoom = zoom
        self.content = content()
        let saved = CardScrollMemory.shared.pageOffset(page)
        _waiting = State(initialValue: saved > 0 ? saved : nil)
    }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            content
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.topLeading)
        .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
        .onScrollGeometryChange(for: CGFloat.self) {
            max(0, $0.contentSize.height - $0.containerSize.height)
        } action: { _, furthest in
            guard let saved = waiting, furthest >= saved * zoom - 1 else { return }
            waiting = nil
            position.scrollTo(y: saved * zoom)
        }
        // From the page's own top, which rests under the bar: `scrollTo` counts from there too.
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentOffset.y + $0.contentInsets.top
        } action: { _, new in
            offset = new / zoom
            if moving { CardScrollMemory.shared.setPage(offset, page) }
        }
        .onScrollPhaseChange { _, phase in
            let wasMoving = moving
            moving = phase == .interacting || phase == .decelerating
            // The cook's own scroll wins over a place still waiting for the page to grow.
            if moving { waiting = nil }
            if wasMoving { CardScrollMemory.shared.setPage(offset, page) }
        }
        // For the tests: where the page is scrolled to.
        .qaMarker(
            RecipeCardIDs.pageScroll, label: "Scrolled \(Int(offset.rounded()))", isShown: true, behind: true)
    }
}

/// One step's text, which scrolls on its own when it's longer than its box even at the smallest
/// text, and puts itself back where it was left: where the
/// cook scrolled it to is kept by recipe and step (`CardScrollMemory`), so picking another step,
/// the timers, Step by Step and back, or leaving the screen never send it to the top.
private struct CardStepScroll<Content: View>: View {
    let recipe: String
    let step: Int
    /// The box's own color, which the fade over its last lines ends in.
    let fill: Color
    @ViewBuilder let content: Content

    @State private var position: ScrollPosition
    @State private var offset: CGFloat
    /// Whether the cook is scrolling it, or it's still coasting.
    @State private var moving = false
    /// Whether there's more text below what's showing.
    @State private var more = false
    /// Whether the step is longer than its box at all.
    @State private var overflows = false

    init(recipe: String, step: Int, fill: Color, @ViewBuilder content: () -> Content) {
        self.recipe = recipe
        self.step = step
        self.fill = fill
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
            if moving { CardScrollMemory.shared.set(new, recipe: recipe, step: step) }
        }
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentSize.height - $0.containerSize.height - $0.contentOffset.y > 8
        } action: { _, new in
            more = new
        }
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentSize.height > $0.containerSize.height + 2
        } action: { _, new in
            overflows = new
        }
        // A fade and an arrow say there's more below.
        .overlay(alignment: .bottom) {
            if more {
                ZStack(alignment: .bottom) {
                    // Solid under the arrow, so it never lies over words.
                    LinearGradient(
                        stops: [
                            .init(color: fill.opacity(0), location: 0), .init(color: fill, location: 0.55),
                            .init(color: fill, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "chevron.compact.down")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(DS.Colors.cardStepNumber)
                        .padding(.bottom, DS.Space.xxs)
                }
                .frame(height: 44)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: more)
        // Kept as the cook scrolls, so leaving while it coasts keeps the place too, and never from
        // the layout's first pass, where the content isn't as tall as it will be and its offset
        // reads as the top.
        .onScrollPhaseChange { _, phase in
            moving = phase != .idle
            if phase == .idle { CardScrollMemory.shared.set(offset, recipe: recipe, step: step) }
        }
        // For the tests: where this box is scrolled to.
        .qaMarker(
            RecipeCardIDs.stepScroll(step), label: "Scrolled \(Int(offset.rounded()))", isShown: overflows, behind: true
        )
    }
}

/// A step's box as one element for VoiceOver and the tests, holding its parts, marked selected
/// when it's the step the cook is on. Its text may scroll inside it, so the box itself is the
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

/// The recipe card's top bar on a phone on its side: the screen's buttons with the dish's name,
/// serves and time on one slim line, so the steps get the screen's height.
struct RecipeCardTopBar: View {
    let dish: CookDish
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
            // The serves and time go when they'd be cut short, as on a small phone.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                    name
                    if !facts.isEmpty {
                        Text(facts)
                            .font(DS.Typography.subheadline)
                            .foregroundStyle(DS.Colors.cardSecondaryText)
                            .lineLimit(1)
                    }
                }
                name
            }
            .padding(.vertical, DS.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(RecipeCardIDs.topBar)
            if let trailing {
                trailing
                    .font(.headline)
                    .fixedSize()
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xxs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            DS.Colors.cardBox
                .overlay(alignment: .bottom) { CardRule() }
                .ignoresSafeArea(edges: [.horizontal, .top])
        }
    }

    private var name: some View {
        Text(dish.recipe.name)
            .font(DS.Typography.headline)
            .foregroundStyle(DS.Colors.cardText)
            .lineLimit(1)
    }

    /// "Serves 4 · 35 min".
    private var facts: String {
        var parts: [String] = []
        if let servings = dish.servings { parts.append(MenuFormat.servings(servings)) }
        if let minutes = dish.recipe.displayMinutes { parts.append(RecipeFormat.minutes(minutes)) }
        return parts.joined(separator: " · ")
    }
}

/// A thin rule under the card's top bar: warm tan on the paper in light, the
/// system's divider in dark, as it was.
private struct CardRule: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Divider().overlay(colorScheme == .light ? DS.Colors.cardHairline : .clear)
    }
}
