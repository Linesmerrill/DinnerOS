import SwiftUI

/// For the UI tests: the recipe card and its steps.
enum RecipeCardIDs {
    static let card = "cook.recipeCard"
    static func step(_ index: Int) -> String { "cook.recipeCard.step.\(index)" }
    /// A step's own ingredients, inside its box, when the ingredients are listed by step.
    static func stepIngredients(_ index: Int) -> String { "cook.recipeCard.step.\(index).ingredients" }
    static let notes = "cook.recipeCard.notes"
}

/// Every step on one screen, like the back of a meal-kit recipe card, with the ingredients beside
/// them like its front: made for an iPad on its stand, so several people can cook from it at
/// once. The whole card is sized to fit the screen; a pinch zooms in and a drag moves around.
///
/// With the ingredients listed by step, each step's box lists its own above its text, and the side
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
    /// Room kept clear at the bottom for running timers.
    let bottomRoom: CGFloat
    @Binding var zoom: CGFloat
    @Binding var timerRequest: CookTimerRequest?
    var timerLabel: (Int) -> String = { String(localized: "Step \($0)") }
    var startTimer: (CookTimerRequest, Int) -> Void = { _, _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The card's scale to the screen: laid out `1 / scale` times the screen's width, then drawn
    /// at `scale`, so it fills the width and just fits the height.
    @State private var scale: CGFloat = 0.8
    @State private var measured: CGFloat = 0
    @State private var passes = 0
    /// The card's last measurement, to aim the next guess.
    @State private var lastMeasure: RecipeCardFit.Measure?
    /// Hidden until its first fit, so it doesn't open at the wrong size and jump.
    @State private var hasFit = false
    @GestureState private var pinch: CGFloat = 1
    /// Where the pinch's fingers first met the screen, to zoom from there.
    @State private var pinchAnchor = CGPoint.zero
    /// How far the card is scrolled, and the way to move it so a pinch keeps its point in place.
    @State private var scrollOffset = CGPoint.zero
    @State private var position = ScrollPosition(point: .zero)

    var body: some View {
        GeometryReader { geometry in
            let screen = CGSize(
                width: geometry.size.width, height: max(1, geometry.size.height - bottomRoom))
            let beside = RecipeCardFit.ingredientsBeside(width: screen.width, height: screen.height)
            let area = RecipeCardFit.gridArea(screen: screen, stepsHoldIngredients: stepsHoldIngredients)
            let columns = RecipeCardFit.columns(
                steps: max(1, stepCount), width: area.width, height: area.height,
                photos: showsPhotos && hasStepPhotos, ingredients: stepsHoldIngredients)
            let photoBeside = RecipeCardFit.photoBesideList(screenWidth: area.width / CGFloat(columns))
            let shown = scale * zoom
            let canvas = screen.width / scale
            ScrollView([.horizontal, .vertical]) {
                card(width: canvas, beside: beside, columns: columns, photoBeside: photoBeside)
                    .frame(width: canvas, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    // The whole size, not just the height: its width changes with every new scale,
                    // so a pass that leaves the height alone still runs the next one (the by-step
                    // card stayed hidden when a pass came out the same height).
                    .onGeometryChange(for: CGSize.self) {
                        $0.size
                    } action: { size in
                        measured = size.height
                        refit(available: screen.height)
                    }
                    .scaleEffect(shown, anchor: .topLeading)
                    .frame(
                        width: screen.width * zoom, height: max(measured * shown, 1), alignment: .topLeading)
            }
            .scrollIndicators(zoom > 1 || measured * scale > screen.height + 1 ? .automatic : .hidden)
            .defaultScrollAnchor(.topLeading)
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGPoint.self) {
                $0.contentOffset
            } action: { _, offset in
                scrollOffset = offset
            }
            // While pinching, the screen grows or shrinks around the fingers; when they lift, the
            // card is laid out at its new zoom and scrolled so the same point stays under them.
            .scaleEffect(
                pinch,
                anchor: UnitPoint(
                    x: pinchAnchor.x / max(1, screen.width), y: pinchAnchor.y / max(1, geometry.size.height))
            )
            .simultaneousGesture(magnify(screen: screen))
            .opacity(hasFit ? 1 : 0)
            .onChange(of: screen) { _, new in restartFit(available: new.height) }
            .onChange(of: textSize) { restartFit(available: screen.height) }
            .onChange(of: showsPhotos) { restartFit(available: screen.height) }
            .onChange(of: dynamicTypeSize) { restartFit(available: screen.height) }
            .onChange(of: layout) { restartFit(available: screen.height) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(RecipeCardIDs.card)
    }

    // MARK: Fitting

    /// The text size picked in the menu, a little larger again for a larger Dynamic Type size,
    /// since fitting the screen would otherwise undo it.
    private var factor: CGFloat {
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

    private func refit(available: CGFloat) {
        guard measured > 0 else { return }
        let now = RecipeCardFit.Measure(scale: scale, contentHeight: measured)
        if passes >= 16 || RecipeCardFit.isSettled(now, available: available, factor: factor) {
            hasFit = true
            return
        }
        let next = RecipeCardFit.nextScale(now, previous: lastMeasure, available: available, factor: factor)
        lastMeasure = now
        passes += 1
        if abs(next - scale) < 0.0001 {
            hasFit = true
        } else {
            scale = next
        }
    }

    private func restartFit(available: CGFloat) {
        passes = 0
        lastMeasure = nil
        refit(available: available)
    }

    private func magnify(screen: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in
                state = min(max(value.magnification, 1 / zoom), 3 / zoom)
            }
            .onChanged { value in
                if pinchAnchor != value.startLocation { pinchAnchor = value.startLocation }
            }
            .onEnded { value in
                let new = min(max(zoom * value.magnification, 1), 3)
                let offset = RecipeCardFit.pinchOffset(
                    offset: scrollOffset, anchor: value.startLocation, ratio: new / zoom)
                zoom = new
                // Once the card has its new size, so the scroll isn't cut short by the old one.
                Task { @MainActor in position.scrollTo(point: offset) }
            }
    }

    // MARK: The card

    private var stepCount: Int {
        if let steps = dish.instructions?.steps, !steps.isEmpty { return steps.count }
        return dish.recipe.steps.count
    }

    /// Whether each step's box lists its own ingredients: by step, and some step uses one.
    private var stepsHoldIngredients: Bool {
        layout == .byStep && groups.contains { $0.index > 0 && !$0.items.isEmpty }
    }

    /// The by-step list's groups, as Step by Step shows them.
    private var groups: [CookStepGroup] { CookStepGroups.shown(dish.stepGroups) }

    private var hasStepPhotos: Bool {
        if let steps = dish.instructions?.steps, !steps.isEmpty { return steps.contains { $0.imageURL != nil } }
        return dish.recipe.steps.contains { $0.imageURL != nil }
    }

    @ViewBuilder
    private func card(width: CGFloat, beside: Bool, columns: Int, photoBeside: Bool) -> some View {
        let padding = DS.Space.xl
        let inner = width - 2 * padding
        let share = RecipeCardFit.sideShare(stepsHoldIngredients: stepsHoldIngredients)
        if beside {
            let ingredientsWidth = max(RecipeCardFit.ingredientsMinWidth, inner * share)
            HStack(alignment: .top, spacing: DS.Space.xl) {
                front(notes: true)
                    .frame(width: ingredientsWidth, alignment: .topLeading)
                grid(width: inner - ingredientsWidth - DS.Space.xl, columns: columns, photoBeside: photoBeside)
            }
            .padding(padding)
        } else {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                front(notes: false)
                grid(width: inner, columns: columns, photoBeside: photoBeside)
                // No column to end, so the notes come after the steps.
                RecipeCardNotes(recipeID: dish.recipe.id)
            }
            .padding(padding)
        }
    }

    /// The card's front: the dish, its serves and time, and the ingredient checklist. By step,
    /// each step's box lists its own, so the front keeps only what no step uses.
    private func front(notes: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xl) {
            CookHeader(dish: dish)
            if stepsHoldIngredients {
                if !dish.saveForLater.isEmpty {
                    CookSaveForLaterCard(notes: dish.saveForLater)
                }
                if groups.contains(where: { $0.index == 0 }) {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(CookStepGroupTitle.text(0))
                            .font(DS.Typography.sectionTitle)
                            .foregroundStyle(DS.Colors.accent)
                            .accessibilityAddTraits(.isHeader)
                        CookIngredientList(dish: dish, session: session, layout: .byStep, cardStep: 0)
                    }
                }
            } else {
                // One list, like the front of the card. Each step's text names its amounts in bold.
                CookIngredientList(dish: dish, session: session, layout: .all)
            }
            if let instructions = dish.instructions {
                SafeTemperaturesFooter(instructions: instructions)
            }
            if notes {
                RecipeCardNotes(recipeID: dish.recipe.id)
            }
        }
        // At its own height: laid out against the steps beside it, the branch lines under a
        // sauce's parts stretched to fill and spread its rows apart.
        .fixedSize(horizontal: false, vertical: true)
        // VoiceOver reads the ingredients, then the steps in order.
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(10_000)
    }

    /// The steps in columns, in order across (1, 2, 3, then 4, 5, 6 under them), each column
    /// stacked at its steps' own heights so a short step leaves no empty box beside a tall one.
    private func grid(width: CGFloat, columns: Int, photoBeside: Bool) -> some View {
        let spacing = DS.Space.m
        let cellWidth = max(1, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let cells = stepCells
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<columns, id: \.self) { column in
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(Array(stride(from: column, to: cells.count, by: columns)), id: \.self) { i in
                        stepBox(cells[i], width: cellWidth, photoBeside: photoBeside)
                            // Read in step order, not down each column.
                            .accessibilitySortPriority(Double(1_000 - cells[i].index))
                    }
                }
                .frame(width: cellWidth, alignment: .topLeading)
            }
        }
        .frame(width: width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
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

    private func stepBox(_ cell: StepCell, width: CGFloat, photoBeside: Bool) -> some View {
        let current = session.current(recipe: dish.recipe.id)
        let isCurrent = current == cell.index
        let ingredients =
            stepsHoldIngredients && groups.contains { $0.index == cell.index && !$0.items.isEmpty }
        return Group {
            if ingredients {
                // Split around the ingredients, so a tap on one ticks it and doesn't also mark
                // the step; the number and the text still mark it.
                // The photo sits beside the list, not over it: above it, a step's photo and its
                // rows ran the six-step card past an iPad's screen at the smallest readable size.
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    stepTop(cell, width: width, photo: !photoBeside)
                        .modifier(stepTap(cell, isCurrent: isCurrent, opensTimers: false))
                    HStack(alignment: .top, spacing: DS.Space.m) {
                        CookIngredientList(dish: dish, session: session, layout: .byStep, cardStep: cell.index)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier(RecipeCardIDs.stepIngredients(cell.index))
                        if photoBeside, showsPhotos, let url = cell.imageURL {
                            let photoWidth = (width - 2 * DS.Space.m) * RecipeCardFit.besideListPhotoShare
                            RecipePhoto(
                                url: url, aspectRatio: 4.0 / 3.0, pointWidth: photoWidth,
                                cornerRadius: DS.Radius.medium
                            )
                            .frame(width: photoWidth)
                            .modifier(stepTap(cell, isCurrent: isCurrent, opensTimers: false))
                        }
                    }
                    stepText(cell)
                        .modifier(stepTap(cell, isCurrent: isCurrent, opensTimers: false))
                }
                .padding(DS.Space.m)
                .accessibilityElement(children: .contain)
                // The timer setup opens from the whole box, as in a step that isn't split: from
                // the text alone it didn't open.
                .modifier(
                    CookStepTap(
                        index: cell.index, dish: dish, session: session, isCurrent: isCurrent,
                        timerRequest: $timerRequest, timerLabel: timerLabel, startTimer: startTimer,
                        marksStep: false))
            } else {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    stepTop(cell, width: width)
                    stepText(cell)
                }
                .padding(DS.Space.m)
                .modifier(stepTap(cell, isCurrent: isCurrent, opensTimers: true))
            }
        }
        .frame(width: width, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .fill(isCurrent ? DS.Colors.accentFill : DS.Colors.surface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .strokeBorder(isCurrent ? DS.Colors.accent : Color.clear, lineWidth: 2)
        }
        .opacity(current == nil || isCurrent ? 1 : 0.6)
        .accessibilityIdentifier(RecipeCardIDs.step(cell.index))
    }

    private func stepTap(_ cell: StepCell, isCurrent: Bool, opensTimers: Bool) -> CookStepTap {
        CookStepTap(
            index: cell.index, dish: dish, session: session, isCurrent: isCurrent,
            timerRequest: $timerRequest, timerLabel: timerLabel, startTimer: startTimer, opensTimers: opensTimers)
    }

    /// The step's number, as on the card's back (steps have no titles of their own), and its photo.
    private func stepTop(_ cell: StepCell, width: CGFloat, photo: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(cell.index.formatted())
                .font(DS.Typography.sectionTitle.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(DS.Colors.onAccent)
                .frame(minWidth: 34, minHeight: 34)
                .background(Circle().fill(DS.Colors.accent))
                .accessibilityLabel(Text("Step \(cell.index)"))
            if photo, showsPhotos, let url = cell.imageURL {
                RecipePhoto(url: url, aspectRatio: 16.0 / 9.0, pointWidth: width, cornerRadius: DS.Radius.medium)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func stepText(_ cell: StepCell) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let step = cell.instruction {
                InstructionStepText(step: step, showsTimers: true)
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

/// The cook's own notes on the recipe card, when there are any: read here, changed in the same
/// editor as Step by Step, in a sheet, since typing into a card shrunk to fit the screen is fiddly.
struct RecipeCardNotes: View {
    let recipeID: String

    @Environment(RecipeLibrary.self) private var library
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
                            .foregroundStyle(DS.Colors.accent)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: DS.Space.s)
                        Button("Edit") { edits = true }
                            .buttonStyle(.dsTextLink)
                            .accessibilityLabel("Edit My Notes")
                    }
                    Text(text)
                        .font(DS.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Colors.subtleFill, in: RoundedRectangle(cornerRadius: DS.Radius.medium))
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
