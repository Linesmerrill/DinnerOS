import SwiftUI

/// The week's chosen meals as large cards, with the servings control on the card. A pending
/// Autopilot proposal shows above them; a past week is read-only apart from cooked and skipped.
struct YourMealsSection: View {
    let flow: WeekAutopilotFlow

    @Environment(PlanStore.self) private var plans
    @Environment(MenuStore.self) private var menu
    @Environment(AutopilotStore.self) private var autopilot
    @Environment(HouseholdStore.self) private var households
    @Environment(EventReporter.self) private var events
    @Environment(PairingsStore.self) private var pairings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var editingEntry: PlanEntry?
    /// Weeks Autopilot was already asked to suggest for this session, so viewing a week twice
    /// doesn't plan it twice.
    @State private var suggestedWeeks: Set<String> = []
    /// Weeks whose review card the member swiped away; hidden at once while the API catches up.
    @State private var dismissedPicks: Set<String> = []
    /// The Menu's height on screen, for the cards' photo shape (`MealCarouselLayout`).
    @State private var menuHeight: CGFloat = 0

    private var entries: [PlanEntry] {
        plans.plan?.entriesInDayOrder(weekStartsOn: plans.weekStartsOn) ?? []
    }

    private var canEdit: Bool {
        households.access?.can(.planEdit) == true
    }

    /// The same photo each `MealCard` will show, for warming the next few cards.
    private var mealPhotoURLs: [URL?] {
        entries.map { entry in
            menu.card(forRecipeID: entry.recipe.id)?.recipe.imageURL
                ?? entry.recipe.imageURLString.flatMap { URL(string: $0) }
        }
    }

    private var isEditable: Bool {
        canEdit && plans.isDraft && menu.selectedTiming != .past
    }

    /// The pending proposal for the shown week, from Autopilot or, before it loads, the menu.
    /// `nil` when there's nothing left to review: no proposal, one with no meals left in it
    /// ("Autopilot suggested 0 meals" asked about nothing), or one the member dismissed.
    private var pendingProposalMeals: Int? {
        guard !dismissedPicks.contains(plans.week.description) else { return nil }
        if let proposal = autopilot.pendingProposal, proposal.week == plans.week.description {
            return proposal.slots.isEmpty ? nil : proposal.slots.count
        }
        if let proposal = menu.menu?.proposal, proposal.isPending, menu.menu?.week == plans.week.description {
            return proposal.plannedMeals > 0 ? proposal.plannedMeals : nil
        }
        return nil
    }

    private var picksDismiss: (() -> Void)? {
        guard isEditable else { return nil }
        return { dismissPicks() }
    }

    /// Dismisses the week's pending picks: the plan doesn't change, and the card goes away.
    private func dismissPicks() {
        let week = plans.week
        withAnimation(.snappy) { _ = dismissedPicks.insert(week.description) }
        Task {
            if autopilot.week == week { try? await autopilot.dismissProposal() }
            await menu.reloadWeek(week)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            MenuSectionHeader(title: String(localized: "Your Meals"), subtitle: subtitle)
                .padding(.horizontal, DS.Space.l)
            content
        }
        .dsSheet(item: $editingEntry) { entry in
            PlanEntryEditor(entry: entry, week: plans.week)
        }
        .task(id: suggestionKey) { await suggestIfOpen() }
        .accessibilityElement(children: .contain)
    }

    /// The pending proposal for the shown week, once Autopilot has loaded it.
    private var inlineProposal: AutopilotProposal? {
        guard let proposal = autopilot.pendingProposal, proposal.week == plans.week.description,
            !proposal.slots.isEmpty
        else { return nil }
        return proposal
    }

    private var suggestionKey: String {
        "\(plans.week)-\(entries.count)-\(autopilot.proposal?.id ?? "none")-\(autopilot.isLoadingWeek)"
    }

    /// A coming week with open nights and nothing suggested yet: ask Autopilot for picks, so
    /// the week shows what it would cook instead of a lone meal. Only once per week per launch,
    /// and never over a proposal the household already accepted or dismissed.
    private func suggestIfOpen() async {
        let week = plans.week
        guard isEditable, menu.selectedTiming != .past, plans.phase == .loaded, autopilot.isConfigured,
            !autopilot.isGenerating, !autopilot.isLoadingWeek, autopilot.week == week, autopilot.proposal == nil,
            autopilot.weekError == nil, !suggestedWeeks.contains(week.description),
            entries.count < (autopilot.profile?.schedule.mealsPerWeek ?? 4)
        else { return }
        suggestedWeeks.insert(week.description)
        try? await autopilot.generate(week: week, prompted: false)
    }

    private var subtitle: String? {
        MenuFormat.yourMealsHeaderSubtitle(
            counts: menu.mealCounts(of: entries).addingGroceryAddOns(pairings.pairings.groceryItems, entries: entries),
            isPast: menu.selectedTiming == .past)
    }

    @ViewBuilder
    private var content: some View {
        switch plans.phase {
        case .idle, .loading:
            MenuCardPlaceholders(count: 2, width: 260)
                .padding(.horizontal, DS.Space.l)
        case .failed(let message):
            MenuSectionError(message: message) {
                Task { await plans.reload() }
            }
            .padding(.horizontal, DS.Space.l)
        case .loaded:
            if inlineProposal == nil, let meals = pendingProposalMeals {
                ReviewPicksCard(meals: meals, review: { flow.sheet = .review }, dismiss: picksDismiss)
                    .padding(.horizontal, DS.Space.l)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            if entries.isEmpty {
                emptyState(suggestionsPending: pendingProposalMeals != nil || autopilot.isGenerating)
                    .padding(.horizontal, DS.Space.l)
            } else {
                mealCards
            }
            if let proposal = inlineProposal {
                SuggestedMealsRow(proposal: proposal, isEditable: isEditable, flow: flow) { flow.sheet = .review }
                    .padding(.top, entries.isEmpty ? 0 : 8)
            } else if autopilot.isGenerating, autopilot.week == plans.week {
                Label("Autopilot is picking meals for the open nights…", systemImage: "sparkles")
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .padding(.horizontal, DS.Space.l)
            }
        }
    }

    @ViewBuilder
    private var mealCards: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Paging cards get unreadable at accessibility sizes; they stack instead.
            VStack(spacing: DS.Space.xl) {
                ForEach(entries) { entry in
                    card(entry)
                }
            }
            .padding(.horizontal, DS.Space.l)
        } else {
            let rows = carouselRows
            ScrollView(.horizontal) {
                // Not lazy: a week has a handful of meals, and a lazy row takes its height from
                // the cards it has laid out so far, so a later card's Cooked/Skip and rating rows
                // spilled under the next section.
                // Names that wrap differently keep one height, so the rows under them line up.
                CardTitleRow {
                    HStack(alignment: .top, spacing: DS.Space.m) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            card(entry, rows: rows)
                                .containerRelativeFrame(.horizontal) { width, _ in
                                    // A phone shows one big card; wider screens show several at a
                                    // readable size and a peek of the next (`MealCarouselLayout`).
                                    MealCarouselLayout.cardWidth(in: width)
                                }
                                .prefetchesPhotos(after: index, in: mealPhotoURLs, pointWidth: MealCard.photoWidth)
                        }
                    }
                    .scrollTargetLayout()
                }
                .padding(.horizontal, DS.Space.l)
            }
            .scrollIndicators(.hidden)
            .carouselInSafeArea()
            .scrollTargetBehavior(.viewAligned)
            // The Menu's height on screen, for the cards' photo shape (`MealCarouselLayout`).
            .onGeometryChange(for: CGFloat.self) {
                $0.bounds(of: .scrollView(axis: .vertical))?.height ?? 0
            } action: { height in
                if abs(height - menuHeight) > 0.5 { menuHeight = height }
            }
        }
    }

    private func card(_ entry: PlanEntry, rows: MealCardRows = .none) -> some View {
        MealCard(
            entry: entry, isEditable: isEditable, card: menu.card(forRecipeID: entry.recipe.id), rows: rows,
            menuHeight: menuHeight
        ) {
            editingEntry = entry
        }
    }

    /// The rows the carousel's cards keep room for, from the week's meals and answers.
    private var carouselRows: MealCardRows {
        MealCardRows.of(
            entries.map { entry in
                let card = menu.card(forRecipeID: entry.recipe.id)
                return MealCardRows.Meal(
                    outcome: events.outcome(for: entry), nightHasPassed: MealNight.hasPassed(date: entry.date),
                    canRate: card != nil, isRated: (1...5).contains(card?.recipe.myRating?.score ?? 0))
            })
    }

    /// The week has nothing in it yet.
    ///
    /// When Autopilot has already suggested meals, the card above is the thing to press, so this
    /// keeps only the hint that meals can be added by hand. Offering a second Autopilot button
    /// beside the first one asked the household to choose between two spellings of the same action.
    @ViewBuilder
    private func emptyState(suggestionsPending: Bool) -> some View {
        if suggestionsPending {
            if isEditable {
                Text(MenuFormat.addMealsHint(libraryIsEmpty: menu.allMeals.isLibraryEmpty))
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            fullEmptyState
        }
    }

    @ViewBuilder
    private var fullEmptyState: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Label(MenuFormat.emptyWeekTitle(isPast: menu.selectedTiming == .past), systemImage: "calendar")
                .font(DS.Typography.headline)
            if isEditable {
                Text("Let Autopilot suggest this week’s dinners, or pick meals yourself.")
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                Button {
                    flow.plan(autopilot: autopilot, plans: plans)
                } label: {
                    Label("Plan with Autopilot", systemImage: "sparkles")
                }
                .buttonStyle(.dsPrimary(.small))
                .disabled(autopilot.isGenerating)
                Text(MenuFormat.addMealsHint(libraryIsEmpty: menu.allMeals.isLibraryEmpty))
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            } else if menu.selectedTiming != .past, !plans.isDraft {
                Text("This week is finalized.")
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.l)
        .background(DS.Colors.surface, in: .rect(cornerRadius: DS.Radius.large))
    }
}

/// The "Autopilot suggested" lines, singular for one meal ("add it"), plural otherwise.
enum AutopilotPicksText {
    static func title(meals: Int) -> String {
        meals == 1
            ? String(localized: "Autopilot suggested 1 meal")
            : String(localized: "Autopilot suggested \(meals) meals")
    }

    static func subtitle(meals: Int) -> String {
        meals == 1
            ? String(localized: "Review, swap, and add it to your week.")
            : String(localized: "Review, swap, and add them to your week.")
    }
}

/// "Autopilot suggested 4 meals" with a button that opens the review sheet.
/// Swipe left or tap the close button to dismiss the picks without changing the plan.
struct ReviewPicksCard: View {
    let meals: Int
    let review: () -> Void
    var dismiss: (() -> Void)? = nil

    @State private var dragX: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Label(AutopilotPicksText.title(meals: meals), systemImage: "sparkles")
                .font(.headline)
                .foregroundStyle(Color.primary)
            Text(AutopilotPicksText.subtitle(meals: meals))
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
            Button("Review Autopilot’s Picks", action: review)
                .buttonStyle(.dsPrimary(.small))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.l)
        .background(.tint.opacity(0.12), in: .rect(cornerRadius: DS.Radius.large))
        .overlay(alignment: .topTrailing) {
            if let dismiss {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Dismiss Autopilot’s Picks")
            }
        }
        .offset(x: dragX)
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    guard dismiss != nil, abs(value.translation.width) > abs(value.translation.height) else { return }
                    dragX = min(0, value.translation.width)
                }
                .onEnded { value in
                    if let dismiss, value.translation.width < -100 {
                        dismiss()
                    } else {
                        withAnimation(.snappy) { dragX = 0 }
                    }
                },
            including: dismiss == nil ? .subviews : .all
        )
        .accessibilityElement(children: .contain)
    }
}

/// One planned meal: the photo, its day, servings, facts, and whether it was cooked.
struct MealCard: View {
    let entry: PlanEntry
    let isEditable: Bool
    let card: MenuCard?
    /// Which optional rows to keep room for, so the week's cards line up.
    var rows: MealCardRows = .none
    /// The Menu's height on screen, for the photo's shape; 0 keeps it 4:3.
    var menuHeight: CGFloat = 0
    let edit: () -> Void

    @Environment(PlanStore.self) private var plans
    @Environment(MenuStore.self) private var menu
    @Environment(MealPlanner.self) private var planner
    @Environment(EventReporter.self) private var events
    @Environment(PantryStore.self) private var pantry
    @Environment(NotificationStore.self) private var notifications
    @Environment(MealSwapStore.self) private var swaps
    @Environment(PairingsStore.self) private var pairings
    /// This meal while what it leaves some of is asked about, after I Made It.
    @State private var makingEntry: PlanEntry?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The card's width, for where its suggestion goes (`MealCardSuggestionPlacement`).
    @State private var width: CGFloat = 0

    private var outcome: EventReporter.EntryOutcome? { events.outcome(for: entry) }

    /// The stars show the menu card's `myRating`, so they need one. Without it the row would ask
    /// again about a meal the member has already rated.
    private var feedbackRecipe: RecipeSummary? { card?.recipe }
    private var isBusy: Bool { planner.busyEntryIDs.contains(entry.id) }

    private var summary: RecipeSummary {
        card?.recipe
            ?? RecipeSummary.placeholder(
                id: entry.recipe.id, name: entry.recipe.name, imageURLString: entry.recipe.imageURLString)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            NavigationLink(value: summary) {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    photo
                    text
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // The stars under the title on every meal, a coming one too, so the week shows how
            // each was liked last time (Merrill, Nov 23).
            switch MealRating.row(canRate: feedbackRecipe != nil, weekAsks: rows.holdsRating) {
            case .shown:
                if let feedbackRecipe {
                    MealRatingRow(recipe: feedbackRecipe, holdsFollowUp: rows.holdsFollowUp, asks: asks)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(Self.ratingRowID)
                }
            case .heldSpace:
                // The menu card isn't loaded, so its rating isn't known: the row's height is kept
                // so the card lines up with its neighbours (`MealCardRows`).
                MealRatingRow.Space(holdsFollowUp: rows.holdsFollowUp)
            case .none:
                EmptyView()
            }
            // What goes well with this meal, on its own card (Merrill, Nov 29): beside the
            // servings control on a wide card, else under it (Hark's build 123 review, round 11).
            if let pairing = shownPairing, placement == .beside {
                MealCardPairingRow(entry: entry, pairing: pairing, beside: stepper(tight: true))
            } else {
                if isEditable {
                    stepper
                }
                if let pairing = shownPairing {
                    MealCardPairingRow(entry: entry, pairing: pairing)
                }
            }
            // What was added with this meal from a suggestion and went on the list rather than
            // the plan: "With Club Crackers". Without it an Add showed nothing (Merrill, Dec 6).
            if let withText = MealCardAddOns.text(pairings.groceryLines(forEntry: entry.id).map(\.name)) {
                Text(withText)
                    .font(.caption)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .lineLimit(2)
                    .accessibilityIdentifier(Self.addOnsRowID)
            }
            // Last, on the left: a meal counts as made unless someone says it wasn't (decision
            // 662), so the row only offers that once the night is over.
            MealOutcomeRow(entry: entry, holdsSpace: rows.holdsOutcome)
        }
        .qaMarker(QAMarkers.mealCardFrame, label: "", isShown: true, behind: true)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        // A short preview, not the lifted card: under the whole card a small iPhone had room for
        // four of Move To's eight days, and Unscheduled was out of reach (Hark's build 123
        // review, round 9).
        .contextMenu {
            menuItems
        } preview: {
            MealCardMenuPreview(summary: summary, day: dayLabel)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(
            Self.cardID(
                entryID: entry.id, isAddOn: isAddOn,
                asks: asks)
        )
        .markMadeWithLeftovers($makingEntry, week: plans.week, recorded: sendNow)
    }

    /// Every card's control the same size: tight on a wide card, where a suggestion may sit
    /// beside it, whether this card has one or not. Only the card with the suggestion had the
    /// narrower control, so it didn't match its neighbour's (Hark's build 124 review).
    private var stepper: some View { stepper(tight: placement == .beside) }

    private func stepper(tight: Bool) -> some View {
        ServingsStepper(
            label: MenuFormat.servings(entry.servings), tight: tight, isBusy: isBusy,
            decrease: { changeServings(-1) }, increase: { changeServings(1) })
    }

    private var placement: MealCardSuggestionPlacement {
        .of(
            cardWidth: width, regularWidth: sizeClass == .regular,
            largeText: dynamicTypeSize > .large)
    }

    /// The suggestion this card shows, if any (`MealCardPairing`).
    private var shownPairing: Pairing? {
        guard Self.showsPairings(isEditable: isEditable, pairings: pairings) else { return nil }
        return MealCardPairing.shown(pairings.suggestions(forEntry: entry.id), mealName: entry.recipe.name)
    }

    /// Suggestions show where the week can be changed: hiding them is a convenience, and the API
    /// enforces `plan.edit`.
    static func showsPairings(isEditable: Bool, pairings: PairingsStore) -> Bool {
        isEditable && !pairings.isForbidden
    }

    /// The meal has been had: marked made, or its night is over and nobody said it wasn't.
    private var asks: Bool {
        MealRating.shows(outcome: outcome, nightHasPassed: MealNight.hasPassed(date: entry.date))
    }

    /// For the UI tests: every card, an add-on's told apart, and the stars on a card.
    static let cardIDPrefix = "menu.mealCard."
    static let addOnCardIDPrefix = "menu.mealCard.addOn."
    static let ratingRowID = "menu.mealRating"
    /// The "With Club Crackers" line, for the UI tests.
    static let addOnsRowID = "menu.mealCardAddOns"
    /// Ends the identifier of a card whose meal asks how it was ("How was it?" over its stars):
    /// made, or its night over. Worked out from the plan alone. Every card shows the stars.
    static let asksSuffix = ".asks"

    static func cardID(entryID: String, isAddOn: Bool, asks: Bool) -> String {
        (isAddOn ? addOnCardIDPrefix : cardIDPrefix) + entryID + (asks ? asksSuffix : "")
    }

    /// A paging card is a little narrower than the screen; `RecipePhoto` refines this once the
    /// card is laid out.
    static let photoWidth: CGFloat = 340

    private var photo: some View {
        RecipePhoto(
            url: summary.imageURL,
            aspectRatio: MealCarouselLayout.photoAspectRatio(
                cardWidth: width, visibleHeight: sizeClass == .regular ? 0 : menuHeight),
            pointWidth: MealCard.photoWidth, title: summary.name
        )
        .overlay(alignment: .topLeading) {
            HStack(spacing: DS.Space.xs) {
                if entry.day == nil && !isAddOn {
                    pickADay
                } else {
                    MenuChip(text: dayLabel, systemImage: "calendar", isProminent: true)
                        .background(.regularMaterial, in: .capsule)
                        .accessibilityHidden(true)
                }
                if isAddOn {
                    AddOnLabel()
                        .accessibilityHidden(true)
                }
            }
            .padding(DS.Space.s)
        }
        .overlay(alignment: .topTrailing) {
            if entry.isFromAutopilot {
                Image(systemName: "sparkles")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(DS.Space.xs)
                    .background(.regularMaterial, in: .circle)
                    .padding(DS.Space.s)
                    .accessibilityLabel("Added by Autopilot")
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: DS.Space.xs) {
                if let minutes = summary.displayMinutes, minutes > 0 {
                    TimeBadge(minutes: minutes, isQuick: summary.timeBand == .quick)
                }
                outcomeBadge
            }
            .padding(DS.Space.s)
            .accessibilityHidden(true)
        }
    }

    /// Garlic bread planned with the pasta is an add-on, not a sixth dinner. The entry says so
    /// on a current server; the menu's card for the recipe answers on an older one.
    private var isAddOn: Bool {
        entry.recipe.isAddon || card?.recipe.isAddon == true
    }

    @ViewBuilder
    private var outcomeBadge: some View {
        switch outcome {
        case .cooked:
            MenuChip(text: String(localized: "Made"), systemImage: "checkmark.circle.fill", isProminent: true)
                .background(.regularMaterial, in: .capsule)
        case .skipped(let reason):
            MenuChip(
                text: reason.map { String(localized: "Not made: \($0.title)") } ?? String(localized: "Not made"),
                systemImage: "xmark.circle.fill"
            )
            .background(.regularMaterial, in: .capsule)
        case nil:
            EmptyView()
        }
    }

    /// The name only: the day, the time, and whether it's an add-on are badges on the photo,
    /// and a customization or note would make this card a different height from its neighbours.
    /// Both still reach VoiceOver through `accessibilityLabel`.
    private var text: some View {
        CardTitle(
            name: entry.recipe.name,
            reservesHeight: MenuCardMetrics.reservesTitleHeight(hasRowBelow: true)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var dayLabel: String {
        entry.day?.name() ?? String(localized: "Pick a day")
    }

    /// A meal without a day (another meal took its night) asks for one, and picks it right here.
    @ViewBuilder
    private var pickADay: some View {
        let chip = Label("Pick a Day", systemImage: "exclamationmark.circle.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xxs)
            .foregroundStyle(.black)
            .background(Color.orange, in: .capsule)
        if isEditable {
            Menu {
                ForEach(PlanDay.week(startingOn: plans.weekStartsOn)) { day in
                    Button(day.name()) {
                        Task { await planner.move(entry, to: day) }
                    }
                }
            } label: {
                chip
            }
            .accessibilityLabel("Pick a day for \(entry.recipe.name)")
        } else {
            chip
                .accessibilityHidden(true)
        }
    }

    private var accessibilityLabel: String {
        var parts = [entry.recipe.name, dayLabel]
        parts += MenuFormat.spokenFacts(minutes: summary.displayMinutes, calories: nil, proteinGrams: nil)
        if summary.timeBand == .quick {
            parts.append(String(localized: "quick"))
        }
        if isAddOn {
            parts.append(String(localized: "add-on"))
        }
        parts.append(MenuFormat.servings(entry.servings))
        if let customized = entry.customizations.first(where: { !$0.label.isEmpty }) {
            parts.append(String(localized: "Customized: \(customized.label)"))
        }
        if !entry.note.isEmpty {
            parts.append(entry.note)
        }
        switch outcome {
        case .cooked: parts.append(String(localized: "Made"))
        case .skipped: parts.append(String(localized: "Not made"))
        case nil: break
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var menuItems: some View {
        Section {
            if events.canMarkMade(entry) {
                Button("I Made It", systemImage: "checkmark.circle") {
                    markCooked()
                }
                .disabled(outcome == .cooked)
            }
            Menu("Didn’t Make It", systemImage: "xmark.circle") {
                ForEach(SkipReason.allCases) { reason in
                    Button(reason.title) { markNotMade(reason) }
                }
                Button("No Reason") { markNotMade(nil) }
            }
        }
        // Open on a past week too: the meal that didn't get made is usually last week's.
        if planner.canMoveToAnotherWeek(entry, isCooked: outcome == .cooked) {
            Section {
                MoveToWeekMenu(entry: entry)
            }
        }
        if isEditable {
            Section {
                if swaps.canSwap(entry, isDraft: plans.isDraft, isCooked: outcome == .cooked) {
                    Button("Try Something Similar", systemImage: "arrow.triangle.2.circlepath") {
                        swaps.start(entry, week: plans.week)
                    }
                }
                Menu("Move To…", systemImage: "arrow.up.and.down.text.horizontal") {
                    ForEach(PlanDay.week(startingOn: plans.weekStartsOn)) { day in
                        Button(day.name()) {
                            Task { await planner.move(entry, to: day) }
                        }
                        .disabled(entry.day == day)
                    }
                    Button("Unscheduled") {
                        Task { await planner.move(entry, to: nil) }
                    }
                    .disabled(entry.day == nil)
                }
                Button("Edit…", systemImage: "pencil", action: edit)
                Button("Remove", systemImage: "trash", role: .destructive) {
                    Task { await planner.remove(entry) }
                }
            }
        }
    }

    private func changeServings(_ delta: Int) {
        Task { await planner.changeServings(entry, by: delta) }
    }

    /// Records the cooked event and sends it right away: the API deducts the recipe from the
    /// pantry when the event is stored. "Save the rest" or "Toss it" is asked first when the
    /// meal leaves some of something to decide about.
    private func markCooked() {
        makingEntry = entry
    }

    /// Records that the meal wasn't made and sends it right away: the API gives back what it
    /// took from the pantry, if it was already counted as made.
    private func markNotMade(_ reason: SkipReason?) {
        events.recipeSkipped(entry, week: plans.week, reason: reason)
        sendNow()
    }

    private func sendNow() {
        Task {
            await events.flush()
            await pantry.refresh()
            await notifications.refreshUnreadCount()
        }
    }
}

/// "Move to Another Week" with the weeks a meal can go to, for a meal that didn't get made:
/// "Next Week (Oct 18 – 24)", and so on.
struct MoveToWeekMenu: View {
    let entry: PlanEntry

    @Environment(PlanStore.self) private var plans
    @Environment(MealPlanner.self) private var planner

    var body: some View {
        Menu("Move to Another Week", systemImage: "calendar.badge.clock") {
            ForEach(planner.weeksToMoveTo, id: \.self) { week in
                Button(title(week)) {
                    Task { await planner.move(entry, toWeek: week) }
                }
            }
        }
    }

    private func title(_ week: ISOWeek) -> String {
        let range = week.rangeLabel(weekStartsOn: plans.weekStartsOn)
        guard let name = MenuFormat.relativeWeekName(week, current: plans.currentWeek) else { return range }
        return "\(name) (\(range))"
    }
}

#Preview("Your Meals") {
    NavigationStack {
        ScrollView {
            YourMealsSection(flow: WeekAutopilotFlow())
                .padding(.vertical)
        }
    }
    .menuPreviewEnvironment()
}

#Preview("Empty, with a proposal") {
    NavigationStack {
        ScrollView {
            YourMealsSection(flow: WeekAutopilotFlow())
                .padding(.vertical)
        }
    }
    .menuPreviewEnvironment(
        plan: PlanPreviewData.emptyPlan, menu: MenuPreviewData.proposalMenu, withProposal: true)
}

/// When a planned meal asks "How was it?" (build 121, Hark's review item 12).
nonisolated enum MealRating {
    /// Whether the stars ask "How was it?": once it's been cooked, marked made, or its night is
    /// over and nobody said it wasn't (decision 662). The stars themselves show on every meal
    /// (Merrill, Nov 23, undoing build 121's stars only on cooked meals).
    static func shows(outcome: MealOutcome?, nightHasPassed: Bool) -> Bool {
        switch outcome {
        case .cooked: true
        case .skipped: false
        case nil: nightHasPassed
        }
    }

    /// The rating row on a planned meal's card: the stars; the same space left empty, so the
    /// card lines up with neighbours that show them; or nothing, when no card can.
    enum Row: Equatable {
        case shown
        case heldSpace
        case none
    }

    /// `canRate`: the card has the menu card's recipe, which carries the member's own rating;
    /// without it the stars could ask again about a meal already rated. `weekAsks`: some card in
    /// the same carousel shows the stars (`MealCardRows`).
    static func row(canRate: Bool = true, weekAsks: Bool) -> Row {
        if canRate { return .shown }
        return weekAsks ? .heldSpace : .none
    }
}

/// Which of a meal card's optional rows ("Didn't make it?", then the stars) the cards in Your
/// Meals keep room for.
///
/// Build 121 kept both rows' space on every card whose night was still ahead, so the cards were
/// one height. But a week with nothing to ask yet (every week on its first day) then had an
/// empty band of about 100 points under every card, and with a rated add-on's hidden "Anything
/// to Change?" a little more, between the servings control and Shared Recipes (Merrill, build
/// 122, Nov 22). Now a row's space is kept only when some card in the week shows that row.
///
/// Build 123 still left an empty band of about 120 points under the servings control on the
/// second and third cards when only the first had "Didn't make it?" and the stars (Hark's
/// review, item 2). Now the stars are on every card, under the title (Merrill, Nov 23), so the
/// only room held is "Didn't make it?"'s one line at the bottom, beside a card whose night is
/// over, and a rated neighbour's follow-up line.
///
/// Worked out from the plan and the answers, never from measured sizes, so nothing about the
/// layout feeds back into it: the carousel's height is settled in one pass, the iPad in
/// landscape has nothing to re-measure while it scrolls (QA, build 121), and every card in a
/// week is one height.
nonisolated struct MealCardRows: Equatable {
    /// Some card shows "Didn't make it?" or "I Made It".
    var holdsOutcome: Bool
    /// Some card shows the stars.
    var holdsRating: Bool
    /// Some card shows the stars already rated, with the follow-up button under them.
    var holdsFollowUp = false

    /// Nothing held: cards stacked one under another (accessibility sizes) needn't line up.
    static let none = MealCardRows(holdsOutcome: false, holdsRating: false)

    /// One meal of the week: its answer, whether its night is over, whether it can be rated (its
    /// menu card is known, which carries the member's own rating), and whether it is.
    struct Meal {
        var outcome: MealOutcome?
        var nightHasPassed: Bool
        var canRate: Bool
        var isRated = false
    }

    static func of(_ meals: [Meal]) -> MealCardRows {
        MealCardRows(
            holdsOutcome: meals.contains {
                MealOutcomeRow.shows(outcome: $0.outcome, nightHasPassed: $0.nightHasPassed)
            },
            holdsRating: meals.contains(where: \.canRate),
            holdsFollowUp: meals.contains { $0.canRate && $0.isRated })
    }
}

/// What a held meal card lifts above its menu: the photo small, the name and the day. Short, so
/// the menu has the screen's height for its rows (`MealCard`'s context menu).
struct MealCardMenuPreview: View {
    let summary: RecipeSummary
    let day: String

    static let photoSide: CGFloat = 64

    var body: some View {
        HStack(spacing: DS.Space.m) {
            RecipePhoto(
                url: summary.imageURL, aspectRatio: 1, pointWidth: Self.photoSide, cornerRadius: DS.Radius.medium,
                title: summary.name, showsTitle: false
            )
            .frame(width: Self.photoSide, height: Self.photoSide)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(summary.name)
                    .font(DS.Typography.body.weight(.semibold))
                    .lineLimit(2)
                Text(day)
                    .font(DS.Typography.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.m)
        .frame(width: 300, alignment: .leading)
        .background(DS.Colors.menuSurface)
    }
}

/// The line on a meal card naming what was added with it from a suggestion.
enum MealCardAddOns {
    /// "With Club Crackers", "With Club Crackers and Coleslaw", or nil for none.
    static func text(_ names: [String]) -> String? {
        let names = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return nil }
        let list = names.formatted(.list(type: .and))
        return String(localized: "With \(list)")
    }
}
