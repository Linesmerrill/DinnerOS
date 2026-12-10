import SwiftUI

/// Autopilot's picks for the open days of a week, shown right under the planned meals as dashed
/// cards: "here's what we'd cook". Press and hold one to shuffle it or leave that day open;
/// Add puts the rest in the week. Why each was picked comes from the server (`reasons`).
struct SuggestedMealsRow: View {
    let proposal: AutopilotProposal
    let isEditable: Bool
    /// Opens the ingredients menu and its sheet; `nil` leaves the menu out (previews).
    var flow: WeekAutopilotFlow? = nil
    let review: () -> Void

    @Environment(AutopilotStore.self) private var autopilot
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var failure: String?
    @State private var isAdding = false

    private var slots: [AutopilotSlot] { proposal.slots.sorted { $0.date < $1.date } }
    private var included: Int { slots.filter { !autopilot.excludedSlotIDs.contains($0.id) }.count }
    private var week: ISOWeek? { ISOWeek(proposal.week) }
    private var picks: AutopilotUseIngredients { week.map { autopilot.useIngredients(for: $0) } ?? .empty }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    Label("Suggested for You", systemImage: "sparkles")
                        .font(.headline)
                    Text(
                        isEditable
                            ? "From what you like and what’s in your pantry. Press and hold one to shuffle it."
                            : "From what you like and what’s in your pantry."
                    )
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    if let summary = picks.summary {
                        Label(summary, systemImage: "carrot")
                            .font(.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, DS.Space.xxs)
                            .accessibilityIdentifier("UseIngredients.summary")
                    }
                }
                Spacer(minLength: 8)
                if isEditable, let flow {
                    ingredientsButton(flow)
                }
                if isEditable {
                    Button {
                        add()
                    } label: {
                        if isAdding {
                            ProgressView()
                        } else {
                            Text(included == 1 ? "Add 1" : "Add \(included)")
                        }
                    }
                    .buttonStyle(.dsPrimary(.small))
                    .disabled(included == 0 || isAdding)
                    .accessibilityLabel(Text("Add \(included) suggested meals to the week"))
                }
            }
            .padding(.horizontal, DS.Space.l)
            cards
            if isEditable, slots.contains(where: { !$0.pairings.isEmpty }) {
                Button("Review Sides and Extras", action: review)
                    .font(.subheadline)
                    .padding(.horizontal, DS.Space.l)
            }
        }
        .alert(
            "Couldn’t Change That",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// The ingredients menu: Pick Ingredients to Use Up, and Clear Ingredients once some are
    /// picked. Filled while some are picked.
    private func ingredientsButton(_ flow: WeekAutopilotFlow) -> some View {
        DSMenuButton(
            isPresented: Binding(get: { flow.showsIngredientsMenu }, set: { flow.showsIngredientsMenu = $0 }),
            anchor: Binding(get: { flow.ingredientsMenuAnchor }, set: { flow.ingredientsMenuAnchor = $0 }),
            accessibilityLabel: "Ingredients to Use Up"
        ) {
            Image(systemName: picks.items.isEmpty ? "carrot" : "carrot.fill")
                .font(.body.weight(.semibold))
                .frame(minWidth: DS.Size.tapTarget, minHeight: DS.ButtonSize.small.height)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("UseIngredients.menu")
        .task(id: proposal.week) {
            if let week { await autopilot.loadUseIngredients(week: week) }
        }
    }

    @ViewBuilder
    private var cards: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: DS.Space.l) {
                ForEach(slots) { slot in card(slot) }
            }
            .padding(.horizontal, DS.Space.l)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: DS.Space.m) {
                    ForEach(slots) { slot in
                        card(slot)
                            .frame(maxHeight: .infinity)
                            .containerRelativeFrame(.horizontal) { width, _ in
                                Self.cardWidth(in: width)
                            }
                    }
                }
                // Every card as tall as the tallest, so the dashed outlines line up when one
                // recipe name or reason takes an extra line.
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
                .padding(.horizontal, DS.Space.l)
            }
            .scrollIndicators(.hidden)
            .carouselInSafeArea()
            .scrollTargetBehavior(.viewAligned)
        }
    }

    /// A card's width in a row `width` wide: a phone shows one card and a peek of the next; a
    /// wider screen gives a suggestion the planned meals' card width above it, however few there
    /// are (build 121 review round 2, Hark's item 12: one suggestion alone was a 575-point banner
    /// with a tall photo under 360-point meal cards).
    static func cardWidth(in width: CGFloat) -> CGFloat {
        MealCarouselLayout.cardWidth(in: width, phoneShare: 0.62)
    }

    /// The photo's shape on a card `width` wide: 4:3, widening on a broad card so the photo is
    /// never much taller than on a planned meal's card above it.
    static func photoAspectRatio(cardWidth width: CGFloat) -> CGFloat {
        max(4.0 / 3.0, width / maxPhotoHeight)
    }

    static let maxPhotoHeight: CGFloat = 300

    private func card(_ slot: AutopilotSlot) -> some View {
        let skipped = autopilot.excludedSlotIDs.contains(slot.id)
        let swapping = autopilot.swappingSlotIDs.contains(slot.id)
        return SuggestedMealCard(slot: slot, isSkipped: skipped, isShuffling: swapping)
            // The day and the badge share one row over the photo, outside the card's link, so
            // they line up and tapping the badge explains it instead of opening the recipe.
            // 16 is the card's padding plus the photo's inset.
            .overlay(alignment: .top) {
                SuggestedCardLabels(slot: slot, showsBadge: !skipped)
                    .padding(.horizontal, DS.Space.l)
                    .padding(.top, DS.Space.l)
            }
            .contextMenu {
                if isEditable {
                    Button("Shuffle", systemImage: "shuffle") { shuffle(slot) }
                        .disabled(swapping)
                    if skipped {
                        Button("Add Back", systemImage: "plus.circle") {
                            autopilot.setSlot(slot.id, included: true)
                        }
                    } else {
                        Button("Leave This Day Open", systemImage: "minus.circle") {
                            autopilot.setSlot(slot.id, included: false)
                        }
                    }
                }
            } preview: {
                // A solid card of its own, not the lifted dashed card: that one has no fill, so
                // its text ran over the page behind it.
                SuggestedMealPreview(slot: slot)
            }
            .accessibilityAction(named: Text("Shuffle")) { shuffle(slot) }
    }

    private func shuffle(_ slot: AutopilotSlot) {
        Task {
            do {
                try await autopilot.swap(slotID: slot.id)
            } catch is CancellationError {
                return
            } catch {
                failure = HouseholdStore.message(for: error)
            }
        }
    }

    private func add() {
        isAdding = true
        Task {
            defer { isAdding = false }
            do {
                try await autopilot.accept()
            } catch is CancellationError {
                return
            } catch {
                failure = HouseholdStore.message(for: error)
            }
        }
    }
}

/// The day and the first badge across the top of a suggestion card. Each gives up words before
/// it gets cut off: "Monday" becomes "M", "Cold and rainy" becomes its cloud, so the row fits a
/// narrow card or a large text size without truncating.
struct SuggestedCardLabels: View {
    let slot: AutopilotSlot
    var showsBadge = true

    private var badge: AutopilotBadge? { showsBadge ? slot.badges.first : nil }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(shortDay: false, compactBadge: false)
            row(shortDay: true, compactBadge: false)
            row(shortDay: false, compactBadge: true)
            row(shortDay: true, compactBadge: true)
        }
    }

    private func row(shortDay: Bool, compactBadge: Bool) -> some View {
        HStack(spacing: DS.Space.xs) {
            dayLabel(short: shortDay)
            Spacer(minLength: 0)
            if let badge {
                AutopilotBadgeButton(badge: badge, onPhoto: true, compact: compactBadge)
            }
        }
    }

    private func dayLabel(short: Bool) -> some View {
        Label(short ? slot.day.shortName() : slot.day.name(), systemImage: "sparkles")
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xxs)
            .background(.regularMaterial, in: Capsule())
            .accessibilityLabel(slot.day.name())
            // Part of the card's own label; only the badge is its own element.
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// One suggested dinner: the photo, the day, the recipe, and why it was picked, drawn with a
/// dashed outline so it reads as a suggestion rather than a planned meal.
struct SuggestedMealCard: View {
    let slot: AutopilotSlot
    let isSkipped: Bool
    let isShuffling: Bool

    /// The card's width once laid out, for the photo's shape.
    @State private var width: CGFloat?

    private var summary: RecipeSummary {
        RecipeSummary.placeholder(
            id: slot.recipe.id, name: slot.recipe.name, imageURLString: slot.recipe.imageURLString)
    }

    var body: some View {
        NavigationLink(value: summary) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                RecipePhoto(
                    url: slot.recipe.imageURL,
                    aspectRatio: SuggestedMealsRow.photoAspectRatio(cardWidth: width ?? 0), pointWidth: 280,
                    cornerRadius: DS.Radius.large, title: slot.recipe.name
                )
                .overlay {
                    if isShuffling {
                        RoundedRectangle(cornerRadius: DS.Radius.large).fill(.black.opacity(0.35))
                        ProgressView().tint(.white)
                    }
                }
                Text(slot.recipe.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if isSkipped {
                    Text("Left open")
                        .font(.caption)
                        .foregroundStyle(DS.Colors.secondaryText)
                } else if !slot.reasonText.isEmpty {
                    Text(slot.reasonText)
                        .font(.caption)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(DS.Space.s)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.xLarge, style: .continuous)
                    .fill(DS.Colors.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.xLarge, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(isSkipped ? 0.3 : 0.8),
                        style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            )
            .opacity(isSkipped ? 0.45 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            Text(
                isSkipped
                    ? "Suggested for \(slot.day.name()): \(slot.recipe.name), left open"
                    : "Suggested for \(slot.day.name()): \(slot.recipe.name). \(slot.reasonText)"
                        + slot.badges.map { " \($0.detail)" }.joined())
        )
        .accessibilityHint(Text("Opens the recipe. Actions: shuffle, or leave this day open."))
    }
}

/// What pressing and holding a suggestion shows above Shuffle and Leave This Day Open: the meal
/// on a solid card, with each reason on its own line instead of one run-on sentence, and the
/// weather explained when the forecast helped pick it.
struct SuggestedMealPreview: View {
    let slot: AutopilotSlot

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecipePhoto(
                url: slot.recipe.imageURL, aspectRatio: 16.0 / 10.0, pointWidth: 340, cornerRadius: 0,
                title: slot.recipe.name
            )
            .overlay(alignment: .top) {
                SuggestedCardLabels(slot: slot)
                    .padding(DS.Space.m)
            }
            VStack(alignment: .leading, spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Text(slot.recipe.name)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    facts
                }
                if !reasons.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        ForEach(Array(reasons.enumerated()), id: \.offset) { _, reason in
                            ReasonLine(reason: reason, badge: slot.badges.first)
                        }
                    }
                }
                if let badge = slot.badges.first, !badge.detail.isEmpty {
                    Label {
                        Text(badge.detail)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: badge.symbol.isEmpty ? "cloud.sun" : badge.symbol)
                            .symbolRenderingMode(.multicolor)
                    }
                    .font(.subheadline)
                    .padding(DS.Space.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: DS.Radius.medium))
                }
            }
            .padding(DS.Space.l)
        }
        .frame(width: dynamicTypeSize.isAccessibilitySize ? 360 : 330)
        .background(DS.Colors.background)
        .accessibilityElement(children: .combine)
    }

    /// The reasons, less the fallback "Ready in 35 min" when the cook time is already shown
    /// just above them.
    private var reasons: [AutopilotText] {
        slot.reasons.filter { !($0.code == "fit" && slot.cookMinutes != nil) }
    }

    private var facts: some View {
        HStack(spacing: DS.Space.s) {
            Label(AutopilotFormat.cookTime(slot.cookMinutes), systemImage: "clock")
                .labelStyle(.titleAndIcon)
            TimeBandBadge(band: slot.timeBand)
            Text(MenuFormat.servings(slot.servings))
        }
        .font(.subheadline)
        .foregroundStyle(DS.Colors.secondaryText)
        .lineLimit(1)
    }
}

/// One reason with an icon for what kind it is, so a list of them scans at a glance.
private struct ReasonLine: View {
    let reason: AutopilotText
    let badge: AutopilotBadge?

    var body: some View {
        Label {
            Text(reason.text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
        }
        .font(.subheadline)
    }

    /// The server's reason codes; anything new falls back to the sparkle.
    private var symbol: String {
        switch reason.code {
        case "weather": badge.map(\.symbol).flatMap { $0.isEmpty ? nil : $0 } ?? "cloud.sun"
        case "season": "leaf"
        case "rating", "feedback": "star"
        case "calendar", "busyWeek", "dayLimit", "weeknight", "quick", "fit": "clock"
        case "pantry": "refrigerator"
        case "useIngredient": "carrot"
        case "holiday": "gift"
        case "orderDate": "shippingbox"
        case "familiar", "conversion": "arrow.clockwise"
        case "learnedMeal", "learnedTaste", "busySkips": "arrow.triangle.2.circlepath"
        case "taste": "heart"
        case "rule", "weekday": "calendar"
        case "guests": "person.2"
        case "new": "sparkle"
        case "notRecently": "clock.arrow.circlepath"
        default: "sparkles"
        }
    }
}
