import SwiftUI

/// For the UI tests: the recipe card and its steps.
enum RecipeCardIDs {
    static let card = "cook.recipeCard"
    static func step(_ index: Int) -> String { "cook.recipeCard.step.\(index)" }
}

/// Every step on one screen, like the back of a meal-kit recipe card, with the ingredients beside
/// them like its front: made for an iPad on its stand, so several people can cook from it at
/// once. The whole card is sized to fit the screen; a pinch zooms in and a drag moves around.
///
/// It uses the cooking screen's own pieces: the checklist, the step text with its bold amounts
/// and timers, and the same tap to mark the step you're on.
struct RecipeCardView: View {
    let dish: CookDish
    let session: CookSession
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

    var body: some View {
        GeometryReader { geometry in
            let screen = CGSize(
                width: geometry.size.width, height: max(1, geometry.size.height - bottomRoom))
            let beside = RecipeCardFit.ingredientsBeside(width: screen.width, height: screen.height)
            let columns = RecipeCardFit.columns(
                steps: max(1, stepCount),
                width: beside ? screen.width * (1 - RecipeCardFit.ingredientsShare) : screen.width,
                height: beside ? screen.height : screen.height * 0.6,
                photos: showsPhotos && hasStepPhotos)
            let shown = scale * zoom * pinch
            let canvas = screen.width / scale
            ScrollView([.horizontal, .vertical]) {
                card(width: canvas, beside: beside, columns: columns)
                    .frame(width: canvas, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: { height in
                        measured = height
                        refit(available: screen.height)
                    }
                    .scaleEffect(shown, anchor: .topLeading)
                    .frame(
                        width: screen.width * zoom * pinch, height: max(measured * shown, 1), alignment: .topLeading)
            }
            .scrollIndicators(zoom > 1 || measured * scale > screen.height + 1 ? .automatic : .hidden)
            .defaultScrollAnchor(.topLeading)
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .simultaneousGesture(magnify)
            .opacity(hasFit ? 1 : 0)
            .onChange(of: screen) { _, new in restartFit(available: new.height) }
            .onChange(of: textSize) { restartFit(available: screen.height) }
            .onChange(of: showsPhotos) { restartFit(available: screen.height) }
            .onChange(of: dynamicTypeSize) { restartFit(available: screen.height) }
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

    private var stepCount: Int {
        if let steps = dish.instructions?.steps, !steps.isEmpty { return steps.count }
        return dish.recipe.steps.count
    }

    private var hasStepPhotos: Bool {
        if let steps = dish.instructions?.steps, !steps.isEmpty { return steps.contains { $0.imageURL != nil } }
        return dish.recipe.steps.contains { $0.imageURL != nil }
    }

    @ViewBuilder
    private func card(width: CGFloat, beside: Bool, columns: Int) -> some View {
        let padding = DS.Space.xl
        let inner = width - 2 * padding
        if beside {
            let ingredientsWidth = max(RecipeCardFit.ingredientsMinWidth, inner * RecipeCardFit.ingredientsShare)
            HStack(alignment: .top, spacing: DS.Space.xl) {
                front
                    .frame(width: ingredientsWidth, alignment: .topLeading)
                grid(width: inner - ingredientsWidth - DS.Space.xl, columns: columns)
            }
            .padding(padding)
        } else {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                front
                grid(width: inner, columns: columns)
            }
            .padding(padding)
        }
    }

    /// The card's front: the dish, its serves and time, and the ingredient checklist.
    private var front: some View {
        VStack(alignment: .leading, spacing: DS.Space.xl) {
            CookHeader(dish: dish)
            // One list, like the front of the card: grouped by step, the list ran several times
            // the screen's height whatever the card's width, so nothing could fit. Each step's
            // text already names its amounts in bold.
            CookIngredientList(dish: dish, session: session, layout: .all)
            if let instructions = dish.instructions {
                SafeTemperaturesFooter(instructions: instructions)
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
    private func grid(width: CGFloat, columns: Int) -> some View {
        let spacing = DS.Space.m
        let cellWidth = max(1, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let cells = stepCells
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<columns, id: \.self) { column in
                VStack(alignment: .leading, spacing: spacing) {
                    ForEach(Array(stride(from: column, to: cells.count, by: columns)), id: \.self) { i in
                        stepBox(cells[i], width: cellWidth)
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

    private func stepBox(_ cell: StepCell, width: CGFloat) -> some View {
        let current = session.current(recipe: dish.recipe.id)
        let isCurrent = current == cell.index
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            // The step's number, as on the card's back. Steps have no titles of their own.
            Text(cell.index.formatted())
                .font(DS.Typography.sectionTitle.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(DS.Colors.onAccent)
                .frame(minWidth: 34, minHeight: 34)
                .background(Circle().fill(DS.Colors.accent))
                .accessibilityLabel(Text("Step \(cell.index)"))
            if showsPhotos, let url = cell.imageURL {
                RecipePhoto(url: url, aspectRatio: 16.0 / 9.0, pointWidth: width, cornerRadius: DS.Radius.medium)
            }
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
        .padding(DS.Space.m)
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
        .modifier(
            CookStepTap(
                index: cell.index, dish: dish, session: session, isCurrent: isCurrent,
                timerRequest: $timerRequest, timerLabel: timerLabel, startTimer: startTimer)
        )
        .accessibilityIdentifier(RecipeCardIDs.step(cell.index))
    }
}
