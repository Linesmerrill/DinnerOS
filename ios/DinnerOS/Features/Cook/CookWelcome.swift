import SwiftUI

/// The first time someone opens the cooking screen: five pages, each a small drawing of the part
/// of the screen it's about and a line or two on what it does. Reopened from the ? button.
struct CookWelcome: View {
    let done: () -> Void

    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pages: [CookWelcomePage] = CookWelcome.pages(isPad: UIDevice.current.userInterfaceIdiom == .pad)

    /// The walkthrough's pages. An iPad picks Step by Step or Recipe Card in its top bar; a phone
    /// picks it from the list button.
    static func pages(isPad: Bool) -> [CookWelcomePage] {
        [
            CookWelcomePage(
                title: "Welcome to Cooking with DinnerOS",
                lines: [
                    "Your ingredients are grouped by the step that uses them.",
                    "Check them off as they go in.",
                    "Press and hold one to flag its product, so you pick a different one next time.",
                ],
                drawing: .ingredients),
            CookWelcomePage(
                title: "Follow the Steps",
                lines: [
                    "Tap a step to highlight it, so you can find your place again.",
                    "Tap a green time to start a timer. Add or take away time before you start it.",
                ],
                drawing: .steps),
            CookWelcomePage(
                title: "Two Ways to Read a Recipe",
                lines: [
                    "Step by Step shows each step with its ingredients.",
                    "Recipe Card fits the whole recipe on one screen, like a card on the counter.",
                    isPad ? "Switch between them at the top." : "Switch between them with the list button at the top.",
                ],
                drawing: .views),
            // The timers float over the recipe and never move it (issue 5).
            CookWelcomePage(
                title: "Run a Few Timers at Once",
                lines: [
                    "Your timers float in a corner, so the recipe never moves.",
                    "Press and hold the edge of your timers, then drag them to any corner.",
                    "Tap a timer to pause it. When one’s done, add a minute or stop it.",
                ],
                drawing: .timers),
            CookWelcomePage(
                title: "Make It Yours",
                lines: [
                    "On the Recipe Card, tap Aa to change the text size, show photos, or pick Light or Dark.",
                    "Tap the list button to show ingredients all together.",
                    "Tap the stacked squares to switch to another dish this week.",
                    "Tap ? to see this guide again. Enjoy!",
                ],
                drawing: .toolbar),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    pageView(pages[index], index: index)
                        .tag(index)
                }
            }
            // The system's page dots were white on a light gray; these use the app's colors.
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack {
                if page < pages.count - 1 {
                    Button("Skip", action: done)
                        .buttonStyle(.dsOutline(.small))
                }
                Spacer()
                Button {
                    if page < pages.count - 1 {
                        if reduceMotion { page += 1 } else { withAnimation { page += 1 } }
                    } else {
                        done()
                    }
                } label: {
                    Text(page < pages.count - 1 ? "Next" : "Start Cooking")
                }
                .buttonStyle(.dsPrimary(.small))
            }
            .padding(DS.Space.xl)
        }
        .frame(idealWidth: 560, idealHeight: 640)
        .background(DS.Colors.background)
        .presentationBackground(DS.Colors.background)
    }

    private func pageView(_ page: CookWelcomePage, index: Int) -> some View {
        // Centered in the page's height: at the top, a tall sheet left a big empty gap above Skip
        // and Next (Hark's build 123 review, round 8).
        GeometryReader { proxy in
            ScrollView {
                pageContent(page, index: index)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
            }
        }
    }

    private func pageContent(_ page: CookWelcomePage, index: Int) -> some View {
        VStack(spacing: DS.Space.xl) {
            CookWelcomeDrawing(kind: page.drawing)
                .frame(maxWidth: Self.columnWidth)
                .frame(height: Self.drawingHeight)
                .accessibilityHidden(true)
            Text(page.title)
                .font(DS.Typography.title)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            // Centered like the title above it.
            VStack(alignment: .center, spacing: DS.Space.sm) {
                ForEach(Array(page.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(DS.Typography.body)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: Self.columnWidth)
            // Right under the text, not at the bottom of the sheet after a big gap.
            CookWelcomeDots(count: pages.count, current: index)
        }
        .padding(.horizontal, DS.Space.xxl)
        .padding(.vertical, DS.Space.l)
    }
}

extension CookWelcome {
    /// The drawing and the text under it share one column.
    fileprivate static let columnWidth: CGFloat = 420
    fileprivate static let drawingHeight: CGFloat = 230
}

/// Which of the walkthrough's pages is showing: the current dot in the accent, the rest gray.
private struct CookWelcomeDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: DS.Space.s) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index == current ? DS.Colors.accent : DS.Colors.secondaryText)
                    .frame(width: DS.Space.s, height: DS.Space.s)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Page \(current + 1) of \(count)"))
    }
}

struct CookWelcomePage {
    let title: LocalizedStringKey
    let lines: [LocalizedStringKey]
    let drawing: CookWelcomeDrawingKind
}

/// Which small drawing a walkthrough page shows.
enum CookWelcomeDrawingKind { case ingredients, steps, views, timers, toolbar }

/// A small drawing of the real screen, in the app's own colors and shapes.
private struct CookWelcomeDrawing: View {
    let kind: CookWelcomeDrawingKind

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DS.Radius.xLarge, style: .continuous)
                .fill(DS.Colors.surface)
                .strokeBorder(Color(.separator))
            content
                .padding(22)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .ingredients: ingredients
        case .steps: steps
        case .views: views
        case .timers: timers
        case .toolbar: toolbar
        }
    }

    private var ingredients: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            heading("Step 1")
            row(checked: true, amount: "2", name: "Scallions", prep: "sliced")
            row(checked: false, amount: "1", name: "Lime", prep: "quartered")
            row(checked: false, amount: "8", name: "Tortillas", prep: nil, flagged: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text("Step 3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            (Text("Stir in ") + Text("1 zucchini").bold() + Text(". Cook until tender, ")
                + Text(Image(systemName: "timer")).foregroundStyle(Color.accentColor)
                + Text(" 2–3 minutes").bold().foregroundStyle(Color.accentColor) + Text("."))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.ml) {
                circleButton("minus")
                Text("3:00")
                    .font(.system(size: 34, weight: .heavy, design: .rounded).monospacedDigit())
                circleButton("plus")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, DS.Space.xxs)
        }
        .padding(DS.Space.ml)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.large).fill(Color.accentColor.opacity(0.12))
        )
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.large).strokeBorder(Color.accentColor, lineWidth: 2))
    }

    /// The recipe behind, the timers floating in the bottom right, and the other three corners
    /// they can be dragged to.
    private var timers: some View {
        ZStack {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                ForEach(0..<6, id: \.self) { line in
                    Capsule().fill(Color.secondary.opacity(0.25))
                        .frame(width: line % 3 == 2 ? 120 : 220, height: 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ForEach(0..<3, id: \.self) { index in
                let corner: Alignment = [.topLeading, .topTrailing, .bottomLeading][index]
                RoundedRectangle(cornerRadius: DS.Radius.large)
                    .strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: 92, height: 56)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner)
            }
            VStack(alignment: .trailing, spacing: DS.Space.xs) {
                timerPill("5:30", name: "Zucchini", progress: 0.1, tint: .accentColor)
                timerPill("Done", name: "Pasta", progress: 1, tint: DS.Colors.onAccent, finished: true)
            }
            .padding(DS.Space.xs)
            .background(RoundedRectangle(cornerRadius: 26).fill(DS.Colors.background.opacity(0.8)))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Color.primary.opacity(0.25)))
            .overlay(alignment: .top) {
                Image(systemName: "hand.point.up.left.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .offset(x: -24, y: -22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            Image(systemName: "arrow.up.left")
                .font(.title.bold())
                .foregroundStyle(Color.accentColor)
        }
    }

    /// Step by Step's steps one under the next, beside the Recipe Card's grid.
    private var views: some View {
        HStack(alignment: .bottom, spacing: DS.Space.xl) {
            VStack(spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ForEach(1..<4, id: \.self) { step in
                        Text("Step \(step)").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                        Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 58, height: 4)
                        Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 40, height: 4)
                    }
                }
                .padding(DS.Space.sm)
                .frame(width: 92, height: 140, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Colors.background))
                Text("Step by Step").font(.caption2).foregroundStyle(DS.Colors.secondaryText)
            }
            VStack(spacing: DS.Space.s) {
                Grid(horizontalSpacing: DS.Space.xs, verticalSpacing: DS.Space.xs) {
                    ForEach(0..<2, id: \.self) { row in
                        GridRow {
                            ForEach(0..<3, id: \.self) { column in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(row * 3 + column + 1)").font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                    Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 30, height: 3)
                                    Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 22, height: 3)
                                }
                                .padding(DS.Space.xs)
                                .frame(width: 44, height: 44, alignment: .topLeading)
                                .background(
                                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
                            }
                        }
                    }
                }
                .padding(DS.Space.sm)
                .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Colors.cardPaper))
                Text("Recipe Card").font(.caption2).foregroundStyle(DS.Colors.secondaryText)
            }
        }
    }

    private var toolbar: some View {
        VStack(spacing: 18) {
            HStack(spacing: 22) {
                toolbarIcon("textformat.size", label: "Text size")
                toolbarIcon("list.bullet.indent", label: "Ingredients")
                toolbarIcon("rectangle.on.rectangle", label: "Other dishes")
            }
            HStack(spacing: DS.Space.m) {
                miniLayout(byStep: true)
                miniLayout(byStep: false)
            }
        }
    }

    // MARK: Pieces

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .padding(.bottom, 3)
            .overlay(alignment: .bottom) { Capsule().fill(Color.accentColor).frame(height: 3).offset(y: 2) }
    }

    private func row(checked: Bool, amount: String, name: String, prep: String?, flagged: Bool = false) -> some View {
        HStack(spacing: DS.Space.m) {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(checked ? Color.accentColor : Color.secondary.opacity(0.6), lineWidth: 1.5)
                .background(RoundedRectangle(cornerRadius: 5).fill(checked ? Color.accentColor : .clear))
                .overlay {
                    if checked {
                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(DS.Colors.onAccent)
                    }
                }
                .frame(width: 22, height: 22)
            Text(amount).foregroundStyle(DS.Colors.secondaryText).frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: DS.Space.xs) {
                    Text(name).fontWeight(.semibold).strikethrough(checked)
                    if flagged {
                        Image(systemName: "flag.fill").font(.caption).foregroundStyle(DS.Colors.warningText)
                    }
                }
                if let prep {
                    Text(prep).font(.caption).italic().foregroundStyle(DS.Colors.secondaryText)
                }
            }
        }
        .font(.callout)
    }

    private func circleButton(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.headline.bold())
            .frame(width: 38, height: 38)
            .background(Circle().fill(Color.accentColor.opacity(0.16)))
            .foregroundStyle(Color.accentColor)
    }

    private func timerPill(
        _ time: String, name: String, progress: Double, tint: Color, finished: Bool = false
    ) -> some View {
        HStack(spacing: DS.Space.sm) {
            ZStack {
                Circle().stroke(tint.opacity(0.25), lineWidth: 3.5)
                Circle().trim(from: 0, to: finished ? 1 : 1 - progress)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: finished ? "bell.fill" : "timer").font(.caption.bold()).foregroundStyle(tint)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(time)
                    .font(.system(.headline, design: .rounded, weight: .heavy).monospacedDigit())
                    .foregroundStyle(
                        finished ? DS.Colors.onAccent : tint == .orange ? DS.Colors.warningText : Color.primary)
                Text(name).fontWeight(.semibold)
                    .font(.caption2)
                    .foregroundStyle(finished ? DS.Colors.onAccent.opacity(0.9) : DS.Colors.secondaryText)
            }
        }
        .padding(.leading, DS.Space.xs)
        .padding(.trailing, DS.Space.ml)
        .padding(.vertical, DS.Space.xs)
        .background(
            Capsule().fill(finished ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(DS.Colors.background)))
    }

    private func toolbarIcon(_ symbol: String, label: String) -> some View {
        VStack(spacing: DS.Space.xs) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 48, height: 48)
                .background(Circle().fill(DS.Colors.background))
                .foregroundStyle(Color.accentColor)
            Text(label).font(.caption2).foregroundStyle(DS.Colors.secondaryText)
        }
    }

    private func miniLayout(byStep: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            ForEach(0..<(byStep ? 2 : 1), id: \.self) { group in
                if byStep {
                    Text("Step \(group + 1)").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.accentColor)
                }
                ForEach(0..<(byStep ? 2 : 5), id: \.self) { _ in
                    HStack(spacing: DS.Space.xxs) {
                        RoundedRectangle(cornerRadius: 2).stroke(Color.secondary, lineWidth: 1).frame(
                            width: 7, height: 7)
                        Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 48, height: 4)
                    }
                }
            }
        }
        .padding(DS.Space.sm)
        .frame(width: 96, height: 84, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(DS.Colors.background))
    }
}

#Preview {
    CookWelcome {}
}
