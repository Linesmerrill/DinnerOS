import SwiftUI

/// "You just got the groceries." One card at a time: weigh out what this week needs, bag the
/// rest one dinner at a time, freeze the bags (docs/shopping-providers.md#the-prep-plan).
///
/// A picture of the counter rather than a paragraph: the ingredient's photo with the amount
/// to keep out, then one frosted card per freezer bag. **Freeze** and **Skip** move to the
/// next card, and a household that closes it half way finds it where it left it. Doing
/// nothing is still fine — nothing is recorded until a card is answered.
///
/// An answer moves to the next card at once: the store keeps it on the phone and saves it in
/// the background, so the checklist never waits on the network (build 123: each Done took about
/// 30 seconds). A save that keeps failing says so above the card, with Try Again.
struct PrepSessionSheet: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(MealPlanner.self) private var planner
    @Environment(\.dismiss) private var dismiss
    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?
    @Environment(HouseholdStore.self) private var households

    @State private var index = 0
    @State private var bags: Int?
    @State private var isBusy = false
    @State private var errorMessage: String?
    /// When the last answer was tapped, until the next item shows: for the UI tests' timing
    /// (PrepPutAwayQATests), shown only as a QA marker.
    @State private var answeredAt: ContinuousClock.Instant?
    @State private var stepMilliseconds: Int?
    @State private var steps = 0
    /// The card's blocks where they'd rest unmoved, by index, and how much of the card shows
    /// above the bar, for `PrepFold`.
    @State private var foldBlocks: [Int: PrepFoldBlockFrame] = [:]
    @State private var visibleHeight: CGFloat = 0

    private var cards: [PrepCard] { shopping.prepSession?.cards ?? [] }
    private var card: PrepCard? { index < cards.count ? cards[index] : nil }
    private var canEdit: Bool { shopping.canConfirm }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Put the Groceries Away")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let problem = shopping.prepSaveProblem {
                        PrepSaveNotice(message: problem.message, retry: shopping.retryPrepSavesNow)
                    }
                }
        }
        .onAppear { startAtFirstUnanswered() }
        // "Keep what's left?" for what was just bought (build 124).
        .task {
            if let id = households.current?.household.id { await leftovers?.load(householdID: id) }
        }
        // The next item (or the summary) is on screen: how long since the tap.
        .task(id: card?.id ?? "summary") {
            guard QAMarkers.isOn, let answeredAt else { return }
            stepMilliseconds = Int((ContinuousClock.now - answeredAt) / .milliseconds(1))
            steps += 1
            self.answeredAt = nil
        }
        .qaMarker(
            "prep.step", label: stepMilliseconds.map { "step \(steps): \($0) ms" } ?? "",
            isShown: stepMilliseconds != nil, behind: true)
    }

    @ViewBuilder
    private var content: some View {
        if let card {
            let presentation = PrepCardPresentation(card: card, chosenBags: bags)
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    if let errorMessage {
                        FormErrorLabel(message: errorMessage)
                    }
                    // What was just bought that might not be worth keeping (build 124).
                    KeepWhatsLeftSection()
                    PrepCardContent(
                        presentation: presentation, canEdit: canEdit, isBusy: isBusy,
                        setBags: { bags = $0 },
                        plan: { suggestion in Task { await plan(suggestion, on: card) } },
                        fold: fold,
                        // Kept across cards: the next card often lays out the same, and then
                        // reports nothing new. A block another card had and this one hasn't
                        // keeps its old place, and moving a block that isn't there moves nothing.
                        report: { index, frame in
                            if foldBlocks[index] != frame { foldBlocks[index] = frame }
                        })
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.vertical, DS.Space.m)
                .coordinateSpace(.named(PrepFoldBlock.space))
            }
            // The container is already the part between the progress line and the bar; its
            // insets are those bars, so they aren't taken off again.
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.containerSize.height
            } action: { _, height in
                if abs(height - visibleHeight) > 0.5 { visibleHeight = height }
            }
            .background(DS.Colors.groupedBackground)
            .safeAreaInset(edge: .top, spacing: 0) { progress }
            // Solid, with the bar's line: under the clear bar the bags and their label showed
            // through, smeared, behind Freeze (build 123 round 12).
            .dsBottomBar(isShown: canEdit, background: DS.Colors.groupedBackground, solid: true) {
                PrepActionBar(
                    presentation: presentation, isBusy: isBusy,
                    finish: { finish(card, bags: presentation.bags) },
                    skip: { skip(card) })
            }
        } else {
            summary
        }
    }

    /// The block the bar would cut, moved to start below it (`PrepFold`).
    private var fold: (index: Int, amount: CGFloat)? {
        let blocks = foldBlocks.keys.sorted().compactMap { foldBlocks[$0] }.map { (top: $0.top, height: $0.height) }
        return PrepFold.push(blocks: blocks, visible: visibleHeight)
    }

    private var progress: some View {
        VStack(spacing: DS.Space.xxs) {
            Text("Item \(index + 1) of \(cards.count)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DS.Colors.secondaryText)
            ProgressView(value: Double(index + 1), total: Double(max(cards.count, 1)))
                .progressViewStyle(.linear)
        }
        .padding(.horizontal)
        .padding(.bottom, DS.Space.s)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    /// What the member sees when there is nothing left — and when there never was. An empty
    /// week is a good outcome, not a blank screen. The bar's Done is the one way out, as on
    /// every item; the title and the line under it never say the same thing, and Go Back shows
    /// only when something was skipped (Hark's build 123 review, round 12).
    @ViewBuilder
    private var summary: some View {
        let text = PrepSummaryText(session: shopping.prepSession, answers: shopping.pendingPrepAnswers)
        VStack(spacing: 0) {
            // What was just bought that might not be worth keeping (build 124), above the end.
            KeepWhatsLeftSection()
                .padding([.horizontal, .top], DS.Space.l)
            ContentUnavailableView {
                // In the app's green, not the system's gray, which read as disabled (Hark's
                // build 124 review).
                Label {
                    Text(text.title)
                } icon: {
                    Image(systemName: text.systemImage)
                        .foregroundStyle(.tint)
                }
            } description: {
                if let detail = text.detail {
                    Text(detail)
                }
            } actions: {
                if let session = shopping.prepSession, let goBack = text.goBackTitle {
                    Button(goBack) { index = firstSkipped(in: session) ?? 0 }
                        .buttonStyle(.dsSecondary(.small))
                }
            }
        }
    }

    // MARK: - Actions

    /// Resumes where the household left off: the first card nobody has answered.
    private func startAtFirstUnanswered() {
        index = cards.firstIndex { !$0.isAnswered } ?? cards.count
        bags = nil
    }

    private func firstSkipped(in session: PrepSession) -> Int? {
        session.cards.firstIndex { $0.status == .skipped }
    }

    /// Shown as finished at once; the store saves it in the background.
    private func finish(_ card: PrepCard, bags: Int) {
        if QAMarkers.isOn { answeredAt = .now }
        errorMessage = nil
        // Zero bags means "nothing to seal"; sending 0 would ask the API for its suggestion.
        shopping.completePrepCard(card, portions: card.freezable && bags > 0 ? bags : nil)
        advance()
    }

    private func skip(_ card: PrepCard) {
        if QAMarkers.isOn { answeredAt = .now }
        errorMessage = nil
        shopping.skipPrepCard(card)
        advance()
    }

    /// Moves to the next card nobody has answered, or to the summary.
    private func advance() {
        bags = nil
        let next = cards.indices.first { $0 > index && !cards[$0].isAnswered }
        index = next ?? cards.firstIndex { !$0.isAnswered } ?? cards.count
    }

    /// Plans the suggested meal through the ordinary planner, so it behaves exactly like a
    /// meal added from the library — same toast, same undo, same events.
    private func plan(_ suggestion: PrepSuggestion, on card: PrepCard) async {
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        let entry = await planner.add(
            recipeID: suggestion.recipeID, name: suggestion.recipeName, to: shopping.week,
            day: PlanDay(rawValue: suggestion.day), servings: suggestion.servings)
        if entry == nil {
            errorMessage = planner.errorMessage ?? String(localized: "That meal couldn’t be added. Try again.")
        }
    }
}

// MARK: - The card

/// One card: the header, the "this week" amount, the freezer bags, the leftover line, and the
/// second-meal suggestions. Store-free, so previews can show every state.
struct PrepCardContent: View {
    let presentation: PrepCardPresentation
    let canEdit: Bool
    let isBusy: Bool
    let setBags: (Int) -> Void
    let plan: (PrepSuggestion) -> Void
    /// The block to start below the bar, and by how much (`PrepFold`).
    var fold: (index: Int, amount: CGFloat)?
    /// Each block's unmoved place, for `PrepFold`.
    var report: ((Int, PrepFoldBlockFrame) -> Void)?

    private var card: PrepCard { presentation.card }

    private func block(_ index: Int) -> PrepFoldBlock {
        let moved = fold.map { index >= $0.index ? $0.amount : 0 } ?? 0
        return PrepFoldBlock(
            index: index, push: fold?.index == index ? moved : 0, shift: moved, report: report)
    }

    /// Spaced tightly enough that the name, the leftover, the week's amount and the bags all
    /// rest above the bar on an iPhone SE (Hark's build 123 review, round 12).
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            header
                .modifier(block(0))
            PrepThisWeekCard(presentation: presentation)
                .modifier(block(1))
            if presentation.hasBags {
                PrepFreezerBags(presentation: presentation, canEdit: canEdit, isBusy: isBusy, setBags: setBags)
                    .modifier(block(2))
                if let label = card.bagLabel, !label.isEmpty {
                    PrepBagLabel(lines: label)
                        .modifier(block(3))
                }
            }
            if !card.freezable {
                // Nothing to bag: the one line of guidance is the whole answer.
                Text(card.instruction)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .modifier(block(4))
            }
            if !card.suggestions.isEmpty {
                PrepSuggestions(suggestions: card.suggestions, isDisabled: isBusy || !canEdit, plan: plan)
                    .modifier(block(5))
            }
            if !card.reminderText.isEmpty, presentation.hasBags {
                Text(card.reminderText)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .modifier(block(6))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            Text(card.name)
                .font(.title2.weight(.semibold))
            if let pack = presentation.packText {
                Text(pack)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            // Under the pack size, so "32 oz pack" adds up on screen with the week's amount and
            // the bags, on every device, above the bar (Hark's build 123 review, round 12: 10 oz
            // and two 10 oz bags from 32 oz left 2 oz unexplained under the fold).
            if let leftover = presentation.leftoverLine {
                Text(leftover)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(presentation.leftoverAccessibilityLabel ?? leftover))
            }
            if card.frozen {
                Label("Already in the freezer", systemImage: "snowflake")
                    .font(.footnote)
                    .foregroundStyle(PrepStyle.ice)
                    .padding(.top, DS.Space.xxs)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A card block's place in the scroll content as it would rest unmoved.
nonisolated struct PrepFoldBlockFrame: Equatable, Sendable {
    let top: CGFloat
    let height: CGFloat
}

/// Reports a card block's unmoved place and, for the block `PrepFold` picked, moves it down to
/// start below the bar. `shift` is how far this block is moved, its own push or an earlier one's.
struct PrepFoldBlock: ViewModifier {
    static let space = "prep.content"

    let index: Int
    let push: CGFloat
    let shift: CGFloat
    let report: ((Int, PrepFoldBlockFrame) -> Void)?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: PrepFoldBlockFrame.self) { [shift] proxy in
                let frame = proxy.frame(in: .named(Self.space))
                return PrepFoldBlockFrame(top: frame.minY - shift, height: frame.height)
            } action: { [index, report] frame in
                report?(index, frame)
            }
            .padding(.top, push)
    }
}

/// The amount to weigh out and leave in the fridge, in the app's green.
private struct PrepThisWeekCard: View {
    let presentation: PrepCardPresentation

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var photoSize: CGFloat = 76

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.m))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.l))
        layout {
            PrepIngredientTile(
                url: presentation.card.imageURL, name: presentation.card.name,
                size: min(photoSize, 140))
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text("This week")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PrepStyle.week)
                Text(presentation.keepText)
                    .font(PrepStyle.readout(.largeTitle))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(presentation.keepCaption)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Colors.groupedSurface, in: PrepStyle.cardShape)
        .overlay(PrepStyle.cardShape.strokeBorder(PrepStyle.week.opacity(0.55), lineWidth: 1.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(presentation.keepAccessibilityLabel))
    }
}

/// One frosted card per freezer bag, with the controls that add and remove bags.
private struct PrepFreezerBags: View {
    let presentation: PrepCardPresentation
    let canEdit: Bool
    let isBusy: Bool
    let setBags: (Int) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            controls
            if dynamicTypeSize.isAccessibilitySize {
                // Large text: one bag per line, full width, so the readout never truncates.
                VStack(alignment: .leading, spacing: DS.Space.sm) { bagCards }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: DS.Space.sm) { bagCards }
                            .padding(.vertical, DS.Space.hairline)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: presentation.bags) { _, newValue in
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                            proxy.scrollTo(newValue, anchor: .trailing)
                        }
                    }
                }
            }
        }
    }

    private var bagCards: some View {
        ForEach(1...presentation.bags, id: \.self) { index in
            PrepBagCard(presentation: presentation, index: index)
                .id(index)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .scale(scale: 0.7, anchor: .leading).combined(with: .opacity),
                            removal: .scale(scale: 0.7).combined(with: .opacity)))
        }
    }

    private var controls: some View {
        HStack(spacing: DS.Space.m) {
            Label("Freezer Bags", systemImage: "snowflake")
                .font(.headline)
                .foregroundStyle(PrepStyle.ice)
            Spacer(minLength: DS.Space.s)
            if canEdit, presentation.bagRange.upperBound > 1 {
                Button {
                    change(to: presentation.bags - 1)
                } label: {
                    Image(systemName: "minus")
                        .frame(minWidth: 20, minHeight: 20)
                }
                .disabled(isBusy || !presentation.canRemoveBag)
                .accessibilityLabel(Text("Remove a bag"))
                .accessibilityValue(Text(presentation.bagCountText))
                Button {
                    change(to: presentation.bags + 1)
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 20, minHeight: 20)
                }
                .disabled(isBusy || !presentation.canAddBag)
                .accessibilityLabel(Text("Add a bag"))
                .accessibilityValue(Text(presentation.bagCountText))
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .tint(PrepStyle.ice)
    }

    /// Adding a bag inserts its card — the direct response to the tap — and says the new
    /// count for VoiceOver.
    private func change(to count: Int) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8)) {
            setBags(count)
        }
        let next = PrepCardPresentation(card: presentation.card, chosenBags: count, locale: presentation.locale)
        AccessibilityNotification.Announcement(next.bagCountAnnouncement).post()
    }
}

/// One bag: the same photo, frosted, with its size and thaw time.
private struct PrepBagCard: View {
    let presentation: PrepCardPresentation
    let index: Int

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var photoSize: CGFloat = 48

    var body: some View {
        let wide = dynamicTypeSize.isAccessibilitySize
        let layout =
            wide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 18))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
        layout {
            PrepIngredientTile(
                url: presentation.card.imageURL, name: presentation.card.name, size: min(photoSize, 96)
            )
            .overlay(alignment: .topTrailing) {
                Image(systemName: "snowflake")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(DS.Space.xxs)
                    .background(PrepStyle.ice, in: .circle)
                    .offset(x: 4, y: -4)
            }
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(presentation.bagText)
                    .font(PrepStyle.readout(.title))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(presentation.thawText)
                    .font(.caption)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.sm)
        .frame(width: wide ? nil : 136, alignment: .leading)
        .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
        .background {
            PrepStyle.cardShape.fill(DS.Colors.groupedSurface)
            PrepStyle.cardShape.fill(frost)
        }
        .overlay(PrepStyle.cardShape.strokeBorder(PrepStyle.ice.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(presentation.bagAccessibilityLabel(index)))
    }

    /// Ice blue at low opacity over the card background: cold, not a status color.
    private var frost: Color {
        PrepStyle.ice.opacity(colorScheme == .dark ? 0.22 : 0.12)
    }
}

/// The primary button, named by what it does, and Skip. Pinned to the bottom (`dsBottomBar`) so
/// the next step is always in reach however long the card is.
///
/// The shared green primary, like every other main action: the freezer's blue was the only
/// blue primary in the app, and white on it read 3.4:1 in light mode (Hark's build 123 review,
/// round 12). The snowflake on the label and the blue on the bags still say "freezer".
private struct PrepActionBar: View {
    let presentation: PrepCardPresentation
    let isBusy: Bool
    let finish: () -> Void
    let skip: () -> Void

    var body: some View {
        Button(action: finish) {
            Label(presentation.buttonTitle, systemImage: presentation.hasBags ? "snowflake" : "checkmark")
        }
        .buttonStyle(.dsPrimary(fullWidth: true))
        .disabled(isBusy)
        Button("Skip This One", action: skip)
            .buttonStyle(.dsTextLink)
            .disabled(isBusy)
    }
}

/// "Couldn't save Ground Pork. Trying again." A quiet line under the checklist, never in the
/// way: the answer is kept and retried on its own, and Try Again only hurries it.
struct PrepSaveNotice: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.sm) {
            Image(systemName: "exclamationmark.arrow.circlepath")
                .foregroundStyle(DS.Colors.secondaryText)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Space.xs)
            Button("Try Again", action: retry)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.horizontal)
        .padding(.vertical, DS.Space.s)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityElement(children: .contain)
    }
}

private struct PrepSuggestions: View {
    let suggestions: [PrepSuggestion]
    let isDisabled: Bool
    let plan: (PrepSuggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text("Or cook it again this week")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(suggestions) { suggestion in
                    Button {
                        plan(suggestion)
                    } label: {
                        PrepSuggestionLabel(suggestion: suggestion)
                            .padding(.vertical, DS.Space.sm)
                            .padding(.horizontal, DS.Space.ml)
                    }
                    .disabled(isDisabled)
                    if suggestion.id != suggestions.last?.id {
                        Divider().padding(.leading, DS.Space.ml)
                    }
                }
            }
            .background(DS.Colors.groupedSurface, in: PrepStyle.cardShape)
        }
    }
}

private struct PrepSuggestionLabel: View {
    let suggestion: PrepSuggestion

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(suggestion.recipeName)
                    .foregroundStyle(.tint)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "plus.circle")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private var detail: String? {
        var parts: [String] = []
        if let day = PlanDay(rawValue: suggestion.day) {
            parts.append(day.name())
        }
        if let minutes = suggestion.cookMinutes {
            parts.append(String(localized: "\(minutes) min"))
        }
        parts += suggestion.reasons.prefix(1)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Shared pieces

/// The prep plan's few deliberate choices, in one place.
enum PrepStyle {
    /// The freezer's ice blue — the same family as the pantry's Freezer tag (`FrozenBadge`).
    static let ice = Color(.systemBlue)
    /// The app's green, named explicitly: `Color.accentColor` follows whatever tint a host
    /// view sets, and "this week" must never drift toward the freezer's blue.
    static let week = Color("AccentColor")
    static let cardShape = RoundedRectangle(cornerRadius: DS.Radius.large, style: .continuous)

    /// A kitchen-scale readout: rounded, heavy, digits that don't shift as the count changes.
    static func readout(_ style: Font.TextStyle) -> Font {
        .system(style, design: .rounded, weight: .heavy).monospacedDigit()
    }
}

/// The ingredient's photo on a rounded square, or the design system's one fallback glyph on the
/// same tile when there is no photo or it can't be loaded — never a broken image.
struct PrepIngredientTile: View {
    let url: URL?
    /// The ingredient's name, for the fallback's letter.
    let name: String
    var size: CGFloat = 88

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // The design system's one thumbnail plate (`IngredientPhoto`'s white with a hairline):
        // on a gray fill, a photo cut out round showed gray corners beside a photo shot on white,
        // and Ground Pork and Ground Beef looked like two styles (Hark's build 122 round 5).
        let fit = IngredientPhotoFit(url: url)
        RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
            .fill(DS.Colors.thumbnailFill)
            .frame(width: size, height: size)
            .overlay {
                // A photo with no dish of its own sits on a drawn one, like the rest (Hark's
                // build 124 review: Ground Turkey filled its tile edge to edge).
                if let plate = fit.plateScale {
                    Circle()
                        .fill(IngredientPhotoPlate.color)
                        .frame(width: size * plate, height: size * plate)
                }
            }
            .overlay {
                CachedImage(
                    key: ImageKey(url: url, pointWidth: size, scale: displayScale), contentMode: fit.contentMode,
                    imageScale: fit.photoScale
                ) {
                    glyph
                } fallback: {
                    glyph
                }
            }
            .clipShape(.rect(cornerRadius: size * 0.2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.2, style: .continuous).strokeBorder(DS.Colors.cardStroke)
            )
            .accessibilityHidden(true)
    }

    private var glyph: some View {
        IngredientFallbackGlyph(name: name, size: size)
    }
}

// MARK: - Bag label

/// What to write on each bag, drawn like a strip of freezer tape, so three kinds of meat in the
/// freezer can be told apart and the thaw reminder's "the Ground Pork bag dated Sep 27" matches.
struct PrepBagLabel: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Label("Write on Each Bag", systemImage: "pencil.and.scribble")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DS.Colors.secondaryText)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(index == 0 ? .body.weight(.semibold) : .subheadline)
                }
            }
            .padding(.horizontal, DS.Space.ml)
            .padding(.vertical, DS.Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PrepStyle.ice.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.Radius.small))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.small)
                    .strokeBorder(PrepStyle.ice.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Write on each bag: \(lines.joined(separator: ", "))"))
    }
}

// MARK: - Banner

/// The week's prep, at a glance: the first item's photo, what this week keeps out, and what
/// goes in the freezer. Opens the checklist. Shown on the Shop tab and in the Pantry, because
/// putting the groceries away belongs to both.
struct PrepSessionBanner: View {
    let session: PrepSession
    let open: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var photoSize: CGFloat = 48
    @ScaledMetric(relativeTo: .subheadline) private var rowPhotoSize: CGFloat = 32

    private var presentation: PrepBannerPresentation { PrepBannerPresentation(session: session) }

    var body: some View {
        if presentation.listsItems {
            itemList
        } else {
            singleItem
        }
    }

    /// Several things to put away: a row for each, so the member sees which at a glance.
    private var itemList: some View {
        Section {
            HStack(spacing: DS.Space.m) {
                Text(presentation.countTitle)
                    .font(.headline)
                Spacer(minLength: 0)
                Button("Start", action: open)
                    .buttonStyle(.dsPrimary(.small))
                    .accessibilityHint(Text("Opens the checklist for putting the groceries away"))
            }
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                // Each row carries its own note, so "Too little to freeze" sits under the item
                // it's about, never between two (build 122).
                ForEach(presentation.rows + presentation.extraRows, id: \.card.id) { row in
                    itemRow(row)
                }
                if let more = presentation.moreText {
                    Text(more)
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            .padding(.vertical, DS.Space.xxs)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(presentation.accessibilityLabel))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text("Start"), open)
        }
    }

    /// The photo, the name, what to do with it ("2 bags, 10 oz each") and, under that, the
    /// extra and what was on hand. Stacked, not trailing, so the size fits on an iPhone SE.
    private func itemRow(_ row: PrepCardPresentation) -> some View {
        HStack(alignment: .top, spacing: DS.Space.sm) {
            PrepIngredientTile(url: row.card.imageURL, name: row.card.name, size: min(rowPhotoSize, 52))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.card.name)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(row.glanceText)
                    .font(PrepStyle.readout(.subheadline))
                    .foregroundStyle(row.hasBags ? DS.Colors.accent : DS.Colors.secondaryText)
                if let note = row.glanceNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var singleItem: some View {
        Section {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.sm))
                : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.m))
            layout {
                HStack(spacing: DS.Space.m) {
                    PrepIngredientTile(
                        url: presentation.card?.imageURL, name: presentation.card?.name ?? "",
                        size: min(photoSize, 72))
                    summary
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(presentation.accessibilityLabel))
                Spacer(minLength: 0)
                Button("Start", action: open)
                    .buttonStyle(.dsPrimary(.small))
                    .accessibilityHint(Text("Opens the checklist for putting the groceries away"))
            }
            .padding(.vertical, DS.Space.hairline)
        }
    }

    @ViewBuilder
    private var summary: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let amount = presentation.amountText {
                Text(presentation.card?.name ?? "")
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                Text(amount)
                    .font(PrepStyle.readout(.headline))
                if let detail = presentation.detailText {
                    Text(detail)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(presentation.detailIsFreezer ? DS.Colors.accent : DS.Colors.secondaryText)
                }
            } else {
                Text(session.headline)
                    .font(.subheadline)
            }
        }
    }
}

// MARK: - Previews

#Preview("One bag") {
    PrepCardPreview(card: PrepPreviewData.oneBag)
}

#Preview("Several bags") {
    PrepCardPreview(card: PrepPreviewData.severalBags)
}

#Preview("No bags, leftover only") {
    PrepCardPreview(card: PrepPreviewData.leftoverOnly)
}

#Preview("No photo") {
    PrepCardPreview(card: PrepPreviewData.noPhoto)
}

#Preview("Dark mode") {
    PrepCardPreview(card: PrepPreviewData.severalBags)
        .preferredColorScheme(.dark)
}

#Preview("Large text") {
    PrepCardPreview(card: PrepPreviewData.oneBag)
        .dynamicTypeSize(.accessibility3)
}

#Preview("Banner") {
    List {
        if let one = PrepPreviewData.session(PrepPreviewData.oneBagJSON) {
            PrepSessionBanner(session: one) {}
        }
        if let several = PrepPreviewData.session(
            PrepPreviewData.severalBagsJSON, PrepPreviewData.noPhotoJSON, PrepPreviewData.leftoverOnlyJSON)
        {
            PrepSessionBanner(session: several) {}
        }
    }
    .environment(\.imageLoader, PrepPreviewData.imageLoader)
}

#Preview("Banner, dark, large text") {
    List {
        if let one = PrepPreviewData.session(PrepPreviewData.noPhotoJSON) {
            PrepSessionBanner(session: one) {}
        }
    }
    .environment(\.imageLoader, PrepPreviewData.imageLoader)
    .preferredColorScheme(.dark)
    .dynamicTypeSize(.accessibility2)
}

/// A card with its bag count held locally, the way the sheet holds it.
private struct PrepCardPreview: View {
    let card: PrepCard?
    @State private var bags: Int?

    var body: some View {
        if let card {
            let presentation = PrepCardPresentation(card: card, chosenBags: bags)
            ScrollView {
                PrepCardContent(
                    presentation: presentation, canEdit: true, isBusy: false, setBags: { bags = $0 }, plan: { _ in }
                )
                .padding(DS.Space.l)
            }
            .background(DS.Colors.groupedBackground)
            .dsBottomBar(background: DS.Colors.groupedBackground, solid: true) {
                PrepActionBar(presentation: presentation, isBusy: false, finish: {}, skip: {})
            }
            .environment(\.imageLoader, PrepPreviewData.imageLoader)
        } else {
            Text("Preview data didn’t decode.")
        }
    }
}
