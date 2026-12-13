import SwiftUI

/// The Shop tab: the week's grocery list matched to saved Walmart products, handed off as
/// add-to-cart links, then "Did you order these?" (Phase 8a).
struct ShopView: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(UsualsStore.self) private var usuals: UsualsStore?

    /// A Shop line's menu, while it's open (`ShopWeekList` sets it).
    @State private var rowMenu: ShopRowMenu?
    @State private var choice: ProductChoice?
    @State private var isEditingStore = false
    @State private var isShowingSavedProducts = false
    @State private var isShowingUsuals = false
    @State private var isAddingItem = false
    @State private var isMatchingProducts = false
    /// The options card, and where its button is (`DSMenuPopover`).
    @State private var showsOptions = false
    @State private var optionsAnchor: CGRect = .zero
    /// The cost card's sheet is held and presented here, not on the card: the card is a list
    /// section that comes and goes with the week's cost (decision 510).
    @State private var weekCostSheet: WeekCostSheet?
    /// Presented from the screen root for the same reason the cost card's sheets are
    /// (decision 510): the banner that opens it is a list section that comes and goes.
    @State private var isShowingPrep = false

    private var household: Household? {
        households.current?.household
    }

    private var isReady: Bool {
        shopping.setupPhase == .loaded && shopping.isConfigured
    }

    /// Hiding Add Item and usuals is a convenience; the API enforces `plan.edit`.
    private var canEditPlan: Bool {
        households.access?.can(.planEdit) == true
    }

    /// The shown week and household, for usuals.
    private var usualsScope: String {
        "\(household?.id ?? "")/\(shopping.week.description)/\(isReady)"
    }

    var body: some View {
        content
            .tabHeader(String(localized: "Shop"))
            .safeAreaInset(edge: .top, spacing: 0) {
                if isReady {
                    VStack(spacing: 0) {
                        ShopWeekSwitcher()
                        if shopping.canSwitchStores {
                            ShopTripStorePicker()
                        }
                    }
                    // Solid: the bar material let the list show through (Hark's build 124 review).
                    .background(DS.Colors.header)
                    .qaCover(.bar)
                }
            }
            .dsSolidHeader()
            .dsMenuPopover(isPresented: $showsOptions, anchor: optionsAnchor, items: optionItems)
            // A line's menu, over the list, the week bar and the Open in Walmart bar, as a system
            // menu would be: under the week bar a small iPhone had room for part of Change
            // Product's menu (Hark's build 123 review, round 8). It's placed wholly on screen.
            .dsMenuPopover(
                isPresented: Binding(get: { rowMenu != nil }, set: { if !$0 { rowMenu = nil } }),
                anchor: rowMenu?.anchor ?? .zero, items: rowMenu?.items ?? [], flips: true
            )
            // Bell, +, more (`TabHeader`): the bell's modifier outside the tab's own toolbar.
            .toolbar { toolbar }
            .notificationsToolbar()
            .dsSheet(isPresented: $isMatchingProducts) {
                MatchProductsSheet()
            }
            .navigationDestination(isPresented: $isShowingSavedProducts) {
                SavedProductsView()
            }
            .navigationDestination(isPresented: $isShowingUsuals) {
                if let household {
                    YourUsualsView(week: shopping.week, householdID: household.id, canEdit: canEditPlan)
                }
            }
            .dsSheet(isPresented: $isAddingItem) {
                if let household {
                    AddItemSheet(week: shopping.week, householdID: household.id)
                }
            }
            .usualsPrompt(usuals, origin: .shop)
            // A new week on the Shop tab asks "Add your usuals?" once.
            .task(id: usualsScope) {
                guard isReady, let household, let usuals else { return }
                await usuals.load(week: shopping.week, householdID: household.id)
                if canEditPlan {
                    usuals.ask(week: shopping.week, householdID: household.id, from: .shop)
                }
            }
            // An added or removed item changes what the week buys.
            .onChange(of: usuals?.revision) {
                Task { await shopping.groceryDidChange() }
            }
            .dsSheet(item: $choice) { choice in
                ChooseProductSheet(choice: choice)
            }
            .dsSheet(isPresented: $isEditingStore) {
                ShopStoreSettingsSheet()
            }
            .dsSheet(item: $weekCostSheet) { sheet in
                WeekCostSheetView(sheet: sheet)
            }
            .dsSheet(isPresented: $isShowingPrep) {
                PrepSessionSheet()
            }
            // Held at the screen root like the others: the bar that opens it comes and goes.
            .dsSheet(
                isPresented: Binding(
                    get: { shopping.isReviewingProducts },
                    set: { if !$0 { shopping.dismissProductReview() } })
            ) {
                ProductDecisionSheet()
            }
            // A meal kit saved in Household changes every comparison. Watched here rather than
            // on the card, which isn't on screen for every week that has a cost to reload.
            .onChange(of: household?.mealKit) {
                Task { await shopping.loadWeekCost() }
            }
            // The week's newest hand-off is what the packages were counted for, so the prep
            // checklist follows it: a new send, or a confirmation, can change what's left over.
            .onChange(of: shopping.weekHandoffs.first?.id, initial: true) { _, handoffID in
                guard handoffID != nil else { return }
                Task { await shopping.loadPrepSession() }
            }
            .task(id: household?.weekScope) {
                guard let household else { return }
                shopping.activate(
                    householdID: household.id, timeZone: household.planningTimeZone,
                    weekStartsOn: household.weekStartsOn)
                await shopping.load()
                // Loaded here too, so an API without the catalog hides the request row before
                // anyone taps it.
                await shopping.loadCatalog()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch shopping.setupPhase {
        case .idle, .loading:
            ProgressView("Loading your store…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tabBarEdge(DS.Colors.groupedBackground)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Load Shopping", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await shopping.load() }
                }
                .buttonStyle(.dsPrimary(.small))
            }
            .tabBarEdge(DS.Colors.groupedBackground)
        case .loaded:
            if shopping.isConfigured {
                // Its own scrim, under its Walmart bar (`ShopWeekList`).
                ShopWeekList(
                    rowMenu: $rowMenu, choose: { choice = $0 }, openStoreSetup: { isEditingStore = true },
                    openWeekCost: { weekCostSheet = $0 }, openPrep: { isShowingPrep = true })
            } else {
                // Read by its text, not its whole rows and headers: a whole Store Number header
                // under the fade turned 30 to 65 points above the bar solid, a blank band (build
                // 137's QA, the first run on an SE and an iPad on its side).
                ShopSetupView()
                    .dsRestingTabBarEdge(DS.Colors.groupedBackground, readsRowText: true)
            }
        }
    }

    private var optionItems: [DSMenuItem] {
        var items: [DSMenuItem] = []
        if usuals != nil {
            items.append(
                DSMenuItem(title: String(localized: "Your Usuals"), systemImage: "arrow.clockwise.heart") {
                    isShowingUsuals = true
                })
        }
        items.append(
            DSMenuItem(title: String(localized: "Saved Products"), systemImage: "bookmark") {
                isShowingSavedProducts = true
            })
        if shopping.canMatchFromWalmart {
            items.append(
                DSMenuItem(
                    title: String(localized: "Match Walmart Products"), systemImage: "arrow.triangle.2.circlepath"
                ) { isMatchingProducts = true })
        }
        if shopping.canEdit {
            items.append(
                DSMenuItem(title: String(localized: "Store Settings"), systemImage: "storefront") {
                    isEditingStore = true
                })
        }
        return items
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isReady {
            if canEditPlan, usuals != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Item", systemImage: TabHeader.addSystemImage) {
                        isAddingItem = true
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                // An opaque card, like the recipe page's (`DSMenuPopover`, Hark's review item 11).
                DSMenuButton(isPresented: $showsOptions, anchor: $optionsAnchor, accessibilityLabel: "Shop Options") {
                    Image(systemName: TabHeader.moreSystemImage)
                }
            }
        }
    }
}

/// The week's match: lines needing a product, ready lines with package counts, and lines
/// left out, with the handoff button pinned below.
private struct ShopWeekList: View {
    /// A line's menu, while it's open: its rows and where its button is. Drawn by `ShopView`,
    /// over the week bar too.
    @Binding var rowMenu: ShopRowMenu?
    let choose: (ProductChoice) -> Void
    let openStoreSetup: () -> Void
    let openWeekCost: (WeekCostSheet) -> Void
    let openPrep: () -> Void

    @Environment(ShoppingStore.self) private var shopping
    @Environment(PlanStore.self) private var plans
    @Environment(PantryStore.self) private var pantry
    @Environment(SpecialtyStore.self) private var specialties
    @Environment(HouseholdStore.self) private var households
    @Environment(GrocerySkipStore.self) private var grocerySkips
    @Environment(UsualsStore.self) private var usuals: UsualsStore?
    @Environment(SameItemStore.self) private var sameItems: SameItemStore?

    @State private var showsNotIncluded = false
    /// The item being linked to another, while the picker is open.
    @State private var sameItemTarget: SameItemTarget?
    @State private var isRequestingStore = false
    @State private var showsLeftOut = false
    /// Lines with a leave-out or put-back in flight, by row ID.
    @State private var working: Set<String> = []
    /// The ingredients those changes are for, so a line shows it's busy whatever row it's on.
    @State private var workingKeys: Set<String> = []
    /// The lines to choose for in Walmart, while that screen is open.
    @State private var walmartChoices: WalmartChoices?
    @State private var isMatchingFromWalmart = false
    @State private var leaveOutError: String?
    /// The skip revision this list already re-matched for, so its own changes don't match twice.
    @State private var handledSkipRevision: Int?
    /// Moved meals whose "Already bought these?" got a No on this phone (`MovedMealDeclines`).
    @State private var declinedMovedMeals = MovedMealDeclines().keys

    /// Leaving something out changes what the week buys, so it needs `plan.edit`, as on the
    /// grocery list. Everyone else sees what's left out, read-only.
    private var canLeaveOut: Bool {
        households.access?.can(.planEdit) == true && !grocerySkips.isForbidden
    }

    var body: some View {
        List {
            if let refreshError = shopping.refreshError {
                FormErrorLabel(message: refreshError)
            }
            // Above "Did you order these?" on purpose: after a Walmart hand-off both are in
            // view, so marking the week ordered is offered at that moment and never assumed.
            if let reminder = shopping.orderReminder, reminder.remind || reminder.ordered {
                OrderReminderBanner(reminder: reminder)
            }
            if shopping.canConfirm, let prep = shopping.prepSession, prep.hasWork {
                PrepSessionBanner(session: prep, open: openPrep)
            }
            if shopping.canConfirm, let handoff = shopping.handoffToReview {
                OpenHandoffBanner(handoff: handoff) {
                    shopping.reviewOpenHandoff()
                }
            }
            WeekCostSection(open: openWeekCost)
            // Send List near the top for every household, as for one with no store
            // (`ShopSetupView`): under the list, Merrill couldn't find it (build 123). A plain row
            // here, so it doesn't compete with the store's own button.
            SendListSection(week: shopping.week, isRow: true)
            switch shopping.proposalPhase {
            case .idle, .loading:
                HStack(spacing: DS.Space.s) {
                    ProgressView()
                    Text("Matching this week’s list…")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .accessibilityElement(children: .combine)
            case .failed(let message):
                Section {
                    FormErrorLabel(message: message)
                    Button("Try Again") {
                        Task { await shopping.reload() }
                    }
                }
            case .loaded:
                if let proposal = shopping.shownProposal {
                    sections(proposal)
                }
            }
            if RequestStoreRow.isShown(shopping) {
                Section {
                    RequestStoreRow { isRequestingStore = true }
                }
            }
        }
        // Clear of the Open in Walmart bar's short fade, so the last row comes out of it whole.
        // Only the fade's own height: a taller margin, and the rest fade's solid part (up to
        // 112 points), drew an opaque band over the list above the bar that hid the first
        // meal at rest (Merrill, build 124).
        .contentMargins(.bottom, ShopHandoffBar.fadeHeight, for: .scrollContent)
        // Meal names and sauce headers fade out under the week bar (`dsFadesAtBarEdge`).
        .dsRowsFadeAtTopEdge()
        // A centered column on iPad, like the bar under it (build 121, review 2).
        .dsReadableForm()
        // Choosing in Walmart, for every line without a product or one line's re-choose.
        .fullScreenCover(item: $walmartChoices) { choices in
            if shopping.writesCart {
                // Fry's: its own catalog, searched here.
                StoreProductSearchView(items: choices.items)
            } else {
                ChooseInWalmartView(items: choices.items)
            }
        }
        .refreshable {
            await shopping.reload()
            await shopping.loadWeekCost()
        }
        // The week's cost and handoffs, kept apart from the match so a slow or missing cost
        // endpoint never holds up the list.
        .task(id: "\(shopping.householdID ?? "")|\(shopping.week)") {
            await shopping.loadWeekCost()
        }
        .dsSheet(isPresented: $isRequestingStore) {
            RequestStoreSheet(openStoreSetup: openStoreSetup)
        }
        .dsSheet(isPresented: $showsLeftOut) {
            SkippedIngredientsSheet(week: shopping.week)
        }
        .dsSheet(item: $sameItemTarget) { target in
            SameItemSheet(
                target: target, choices: { sameItemChoices(for: target, offered: $0) },
                loadOffered: { await sameItemsOffered() }
            ) { choice in
                link(target, to: choice)
            }
        }
        .alert("Couldn’t Change That", isPresented: Binding(presenting: $leaveOutError)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(leaveOutError ?? "")
        }
        .task(id: shopping.householdID) {
            // Put Back needs the household's skips, and the review sheet reads them.
            guard let householdID = shopping.householdID else { return }
            await grocerySkips.activate(householdID: householdID)
            handledSkipRevision = grocerySkips.revision
        }
        // Left out or put back on the grocery list, a recipe, or the review sheet.
        .onChange(of: grocerySkips.revision) { _, revision in
            guard revision != handledSkipRevision else { return }
            handledSkipRevision = revision
            Task { await shopping.groceryDidChange() }
        }
        // The tab bar's scrim on the list itself, inside the Walmart bar below, so the bar draws
        // over it: on the whole Shop screen its fade lay across the bar's note ("What you picked
        // is in your Walmart cart"), washing out its last line on every phone (Hark's review,
        // build 121 round 2).
        // With the Walmart bar up, the bar's own fade is the one over the list; the scrim's fade
        // on top of it ghosted rows above the bar (Hark's build 123 review, round 12).
        .dsRestingTabBarEdge(DS.Colors.groupedBackground, showsFade: !showsHandoffBar, readsRowText: true)
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .qaMarker(
                    "qa.shopBarFade", label: "fade \(Int(ShopHandoffBar.fadeHeight))/0", isShown: showsHandoffBar
                )
                .allowsHitTesting(false)
        }
        // The bar takes only its own height (its button and caption): the list stops right above
        // it, or scrolls under it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Also while a notice is up: "nothing to add" arrives exactly when there are no
            // lines left to show, and would otherwise never be seen.
            if showsHandoffBar, let proposal = shopping.proposal {
                ShopHandoffBar(proposal: proposal, chooseProducts: { chooseProducts(proposal) })
            }
        }
    }

    /// Opens Walmart to choose a product for every line without one.
    private func chooseProducts(_ proposal: ShoppingProposal) {
        walmartChoices = WalmartChoices(items: proposal.needsProduct.map(WalmartChooser.Item.init(line:)))
    }

    /// Whether the Walmart bar shows under the list. Also while a notice is up: "nothing to add"
    /// arrives exactly when there are no lines left to show.
    private var showsHandoffBar: Bool {
        guard shopping.proposalPhase == .loaded, let proposal = shopping.proposal else { return false }
        return !proposal.lines.isEmpty || !proposal.needsDecision.isEmpty || shopping.linkNotice != nil
    }

    @ViewBuilder
    private func sections(_ proposal: ShoppingProposal) -> some View {
        let needsProduct = proposal.needsProduct
        let notIncluded = proposal.notIncluded
        if proposal.lines.isEmpty && needsProduct.isEmpty && proposal.needsDecision.isEmpty {
            ContentUnavailableView {
                Label("Nothing to Buy", systemImage: "cart")
            } description: {
                Text(
                    "You have everything on this week’s grocery list. Add recipes to your plan, or uncheck items on the grocery list."
                )
            }
            .listRowBackground(Color.clear)
        }
        // Every line without a product, chosen one after another inside Walmart. With the rest
        // already in the cart, the button sits in the pinned bar over its note instead, so the
        // note never lies over it (Hark's build 136 review, Duo).
        let chooseInBar = ShopHandoffBar.offersChoose(shopping: shopping, proposal: proposal)
        if shopping.canEdit, !proposal.needsProduct.isEmpty,
            !chooseInBar || (shopping.writesCart && shopping.canMatchFromWalmart)
        {
            Section {
                // Fry's can start from what the household already buys at Walmart.
                if shopping.writesCart, shopping.canMatchFromWalmart {
                    Button {
                        isMatchingFromWalmart = true
                    } label: {
                        Label("Use Your Walmart Products", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .dsSheet(isPresented: $isMatchingFromWalmart) {
                        MatchProductsSheet()
                    }
                }
                if !chooseInBar {
                    Button {
                        chooseProducts(proposal)
                    } label: {
                        Label(
                            ShopHandoffText.chooseTitle(proposal.needsProduct.count, store: shopping.providerName),
                            systemImage: "cart.badge.plus")
                    }
                }
            } footer: {
                DSSectionFooter {
                    if !chooseInBar {
                        Text(
                            shopping.writesCart
                                ? "Search \(shopping.providerName) for each item and tap the one to buy."
                                : "Walmart opens here with each item along the top. Tap a product, then Use This."
                        )
                        .dsRestText(.lines, font: .footnote)
                    }
                }
            }
        }
        let layout = ShopMealLayout(proposal: proposal)
        ForEach(Array(layout.groups.enumerated()), id: \.element.id) { index, group in
            Section {
                if canLeaveOut, let movedFrom = group.meal?.movedFromBoughtWeek,
                    MovedMealPrompt.shows(
                        for: group, declined: declinedMovedMeals, householdID: shopping.householdID,
                        week: shopping.week)
                {
                    ShopMovedMealPrompt(
                        question: MovedMealPrompt.question(movedFrom: movedFrom, week: shopping.week),
                        isWorking: working.contains(movedMealRowID(group)),
                        yes: { haveMovedMeal(group) }, no: { declineMovedMeal(group) })
                }
                ForEach(group.rows) { row in
                    mealRow(row, in: group)
                }
                ForEach(group.components) { component in
                    let notMade = component.isNotMade(skips: grocerySkips.items, recipeID: group.meal?.recipeID)
                    ShopComponentHeader(
                        component: component, isNotMade: notMade, canEdit: canLeaveOut && group.meal != nil,
                        isWorking: working.contains(component.id),
                        leaveOut: { scope in leaveOut(component: component, in: group, scope: scope) },
                        putBack: { putBack(component: component, in: group) }
                    )
                    .dsFadesAtBarEdge()
                    ForEach(component.rows) { row in
                        mealRow(row, in: group, inComponent: true, componentLeftOut: notMade)
                    }
                }
            } header: {
                // A meal's name fades out whole on its way under the week bar, never resting
                // there cut in half (Hark's build 122 round 5, item 9).
                ShopMealHeader(group: group)
                    .dsFadesAtBarEdge()
            } footer: {
                if index == layout.groups.count - 1 {
                    mealsFooter(
                        needsProduct: !needsProduct.isEmpty, hasMeals: layout.groups.contains { $0.meal != nil })
                }
            }
        }
        // One name for what isn't bought, "Skipped Items" (Hark's build 124 review: "Not Added
        // to Your Cart" and "Skipped Items" were two names for it). With items already at home
        // it's the list under the cart, and the household's skips are a tap away inside it.
        let hasSkips = !proposal.leftOut.isEmpty || !grocerySkips.items.isEmpty
        if hasSkips, notIncluded.isEmpty {
            Section {
                Button {
                    showsLeftOut = true
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: DS.Space.hairline) {
                            Text(ShopSkippedText.title(count: nil))
                            Text("Things you already have or chose not to buy")
                                .font(.footnote)
                        }
                    } icon: {
                        Image(systemName: "cart.badge.minus")
                    }
                }
                .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        if !proposal.linesInCart.isEmpty || !proposal.otherInCart.isEmpty {
            InWalmartCartSection(
                proposal: proposal, packages: packagesBinding(for:),
                changeProduct: { walmartChoices = WalmartChoices(items: [WalmartChooser.Item(line: $0)]) })
        }
        if !notIncluded.isEmpty {
            Section {
                DisclosureGroup(isExpanded: $showsNotIncluded) {
                    ForEach(notIncluded) { line in
                        ExcludedLineRow(line: line)
                    }
                    if hasSkips {
                        Button("Change What You Skip") { showsLeftOut = true }
                    }
                } label: {
                    Text(ShopSkippedText.title(count: notIncluded.count))
                        .foregroundStyle(Color.primary)
                }
            } footer: {
                DSSectionFooter {
                    Text(
                        "Items you already have at home, or already checked off on your grocery list, won’t be added to your \(shopping.providerName) cart."
                    )
                    // Read by its lines like the other footers, so the fade rests between them
                    // instead of hiding all three behind a 100-point blank band (build 152's
                    // matrix, the Duo at the end of the list).
                    .dsRestText(.lines, font: .footnote)
                }
            }
        }
    }

    @ViewBuilder
    private func mealsFooter(needsProduct: Bool, hasMeals: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            // Only items added by hand: there's no meal to explain.
            if hasMeals {
                Text(
                    shopping.opensListPage
                        ? "If several meals use an item, it’s bought once and listed under the first meal. \(shopping.providerName) picks the size."
                        : "If several meals use an item, it’s bought once and listed under the first meal. We work out how many to buy from the package size."
                )
                .dsRestText(.lines, font: .footnote)
            }
            if needsProduct {
                Text(
                    shopping.canEdit
                        ? "Choose a \(shopping.providerName) product once and it’s used every week."
                        : "Your role can’t choose products."
                )
                .dsRestText(.lines, font: .footnote)
            }
        }
    }

    /// One line under a meal: the purchase itself where it's bought, a pointer to it under the
    /// other meals that use it, or a struck-through line the household left out.
    @ViewBuilder
    private func mealRow(
        _ row: ShopMealLayout.Row, in group: ShopMealLayout.Group, inComponent: Bool = false,
        componentLeftOut: Bool = false
    ) -> some View {
        // A part of a sauce can be had or skipped on its own, like any other item. When the whole
        // sauce is skipped, its header's Put Back is the one way back.
        let options = componentLeftOut ? nil : removeOptions(for: row, in: group)
        Group {
            switch row.kind {
            case .line(let line) where row.isPrimary:
                ReadyLineRow(
                    line: line, packages: packagesBinding(for: line), canEdit: shopping.canEdit,
                    listPage: shopping.opensListPage,
                    changeProduct: { walmartChoices = WalmartChoices(items: [WalmartChooser.Item(line: line)]) },
                    fixPackageSize: { choose(ProductChoice(line: line, packageSizeFix: $0)) },
                    mealNote: ShopMealText.note(for: row), remove: options,
                    changeProductFor: {
                        walmartChoices = WalmartChoices(items: [WalmartChooser.Item(line: line, option: $0)])
                    },
                    useUsualProduct: { useUsualProduct(line, rowID: row.id) },
                    ownLines: ownLineKeys,
                    openMenu: { rowMenu = ShopRowMenu(anchor: $0, items: $1) })
            case .line(let line):
                SharedLineRow(
                    row: row, detail: ShopMealText.boughtWith(row, packages: shopping.packages(for: line)),
                    isWorking: working.contains(row.id), remove: options)
            case .needsProduct(let line) where row.isPrimary:
                NeedsProductRow(
                    line: line, canChoose: shopping.canEdit, mealNote: ShopMealText.note(for: row), remove: options
                ) {
                    walmartChoices = WalmartChoices(items: [WalmartChooser.Item(line: line)])
                }
            case .needsProduct:
                SharedLineRow(
                    row: row, detail: ShopMealText.boughtWith(row, packages: nil),
                    isWorking: working.contains(row.id), remove: options)
            case .needsDecision(let line) where row.isPrimary:
                NeedsDecisionRow(
                    line: line, canChoose: shopping.canEdit, mealNote: ShopMealText.note(for: row), remove: options,
                    rechoose: { walmartChoices = WalmartChoices(items: [WalmartChooser.Item(line: line)]) },
                    leaveOut: { Task { await shopping.leaveOut(line) } })
            case .needsDecision:
                SharedLineRow(
                    row: row, detail: ShopMealText.decideUnder(row),
                    isWorking: working.contains(row.id), remove: options)
            case .leftOut(let line):
                LeftOutShopRow(
                    row: row, text: line.text, canPutBack: canLeaveOut && !componentLeftOut,
                    isWorking: working.contains(row.id), notTheSame: notTheSame(for: row)
                ) {
                    putBack(line, rowID: row.id)
                }
            }
        }
        .padding(.leading, inComponent ? 12 : 0)
        // A row that's still to buy shows it's being changed, so a tap is never a dead button.
        .overlay(alignment: .trailing) {
            if workingKeys.contains(row.ingredientKey), !row.isLeftOut {
                ProgressView().padding(.trailing, 4)
            }
        }
    }

    /// The keys of the week's lines, so a usual line doesn't offer a meal that has its own.
    private var ownLineKeys: Set<String> {
        guard let proposal = shopping.shownProposal else { return [] }
        return Set(proposal.lines.map(\.ingredientKey) + proposal.excluded.map(\.ingredientKey))
    }

    /// "Remove": off the list (have it this week, always have it) or out of the recipe (this meal,
    /// every recipe). `nil` when this member can't, or for a pairing, which is removed from the
    /// grocery list instead.
    private func removeOptions(for row: ShopMealLayout.Row, in group: ShopMealLayout.Group) -> ShopRemoveOptions? {
        let name = row.name
        let key = row.ingredientKey
        // An item a member added comes off the list; there's no recipe to leave it out of.
        if row.isAdded {
            guard let usuals, let householdID = shopping.householdID, households.access?.can(.planEdit) == true
            else { return nil }
            var options = ShopRemoveOptions(name: name, mealName: nil, justThisMeal: nil, thisWeek: {}, always: {})
            let week = shopping.week
            options.removeFromList = {
                change(rowID: row.id, keys: [key]) {
                    try await usuals.remove(ingredientKey: key, week: week, householdID: householdID)
                }
            }
            return options
        }
        guard canLeaveOut, !row.isLeftOut, row.share?.extra != true else { return nil }
        var options = ShopRemoveOptions(name: name, mealName: nil, justThisMeal: nil, thisWeek: {}, always: {})
        if let recipeID = row.recipeID, let meal = group.meal {
            options.mealName = meal.recipeName
            options.justThisMeal = {
                leaveOut(.leaveOut(ingredientKey: key, name: name, recipeID: recipeID), key: key, rowID: row.id)
            }
        }
        options.skipForMeal = { recipeID in
            leaveOut(.leaveOut(ingredientKey: key, name: name, recipeID: recipeID), key: key, rowID: row.id)
        }
        options.thisWeek = {
            // Only this meal's part: the week's other meals that use it still buy it.
            leaveOut(
                .haveThisWeek(ingredientKey: key, name: name, recipeID: row.recipeID, week: shopping.week),
                key: key, rowID: row.id)
        }
        options.alwaysHave = {
            change(rowID: row.id, keys: [key]) {
                // The pantry may not be open yet this session (its tab never visited).
                if let householdID = shopping.householdID, pantry.householdID != householdID {
                    await pantry.activate(householdID: householdID)
                }
                _ = try await pantry.add(ShopRemoveOptions.staple(name: name))
            }
        }
        options.always = {
            leaveOut(.always(ingredientKey: key, name: name), key: key, rowID: row.id)
        }
        if sameItems != nil {
            options.alsoCalled = row.alsoCalled
            options.sameAs = {
                sameItemTarget = SameItemTarget(
                    key: key, name: name, alsoCalled: row.alsoCalled.map(\.name), rowID: row.id)
            }
            options.notTheSame = notTheSame(for: row)
        }
        return options
    }

    /// Makes one of the row's other names its own item again; `nil` when this member can't.
    private func notTheSame(for row: ShopMealLayout.Row) -> ((SameItemName) -> Void)? {
        guard sameItems != nil, canLeaveOut else { return nil }
        let key = row.ingredientKey
        return { other in
            guard let sameItems, let householdID = shopping.householdID else { return }
            change(rowID: row.id, keys: [key]) {
                try await sameItems.unlink(linkID: other.linkID, householdID: householdID)
            }
        }
    }

    /// This week's other items, then past weeks' (from the API), then the pantry's, that `target`
    /// can be the same as.
    private func sameItemChoices(for target: SameItemTarget, offered: [SameItemChoice]) -> [SameItemChoice] {
        let proposal = shopping.proposal
        let list =
            (proposal?.lines.map { (key: $0.ingredientKey, name: $0.name) } ?? [])
            + (proposal?.excluded.map { (key: $0.ingredientKey, name: $0.name) } ?? [])
        let stocked = pantry.items.map { (key: $0.ingredientID ?? "name:\($0.key)", name: $0.displayName) }
        return SameItemChoice.choices(
            for: target.key, name: target.name, alsoCalled: target.alsoCalled, listItems: list, pantryItems: stocked,
            offered: offered)
    }

    /// The API's choices for the shown week, past weeks included; empty when it can't say.
    private func sameItemsOffered() async -> [SameItemChoice] {
        guard let sameItems, let householdID = shopping.householdID else { return [] }
        return await sameItems.choices(householdID: householdID, week: shopping.week.description)
    }

    /// Buys `target` as `choice` from now on, then re-matches so the two show as one line.
    private func link(_ target: SameItemTarget, to choice: SameItemChoice) {
        guard let sameItems, let householdID = shopping.householdID else { return }
        let request = SameItemRequest(
            variantKey: target.key, variantName: target.name, keptKey: choice.key, keptName: choice.name)
        change(rowID: target.rowID, keys: [target.key, choice.key]) {
            try await sameItems.link(request, householdID: householdID)
        }
    }

    private func leaveOut(
        component: ShopMealLayout.Component, in group: ShopMealLayout.Group, scope: GrocerySkipScope
    ) {
        let key = GroceryComponentKey.skipKey(for: component.component)
        let request: GrocerySkipRequest
        switch scope {
        case .recipe:
            guard let meal = group.meal else { return }
            request = .leaveOut(ingredientKey: key, name: component.name, recipeID: meal.recipeID)
        default:
            request = .always(ingredientKey: key, name: component.name)
        }
        leaveOut(request, keys: Set(component.rows.map(\.ingredientKey)), rowID: component.id)
    }

    /// Makes the component again. Its items skipped on their own (already have it) stay skipped.
    private func putBack(component: ShopMealLayout.Component, in group: ShopMealLayout.Group) {
        let skips = component.notMadeSkips(in: grocerySkips.items, recipeID: group.meal?.recipeID)
        resume(skips, keys: Set(component.rows.map(\.ingredientKey)), rowID: component.id)
    }

    private func movedMealRowID(_ group: ShopMealLayout.Group) -> String { "moved|\(group.id)" }

    /// "Yes, I have them" on a moved meal: each of its lines Have It This Week, that meal only.
    private func haveMovedMeal(_ group: ShopMealLayout.Group) {
        let requests = MovedMealPrompt.haveRequests(for: group, week: shopping.week)
        guard !requests.isEmpty else { return }
        change(
            rowID: movedMealRowID(group), keys: Set(requests.map(\.ingredientKey)),
            holds: requests.map { ShoppingHold($0) }
        ) {
            for request in requests {
                try await grocerySkips.skip(request, householdID: shopping.householdID)
            }
        }
    }

    /// "No": the meal's lines stay to buy, and the question doesn't come back for it this week.
    private func declineMovedMeal(_ group: ShopMealLayout.Group) {
        guard let meal = group.meal else { return }
        let key = MovedMealPrompt.declineKey(
            householdID: shopping.householdID, week: shopping.week, recipeID: meal.recipeID)
        MovedMealDeclines().decline(key)
        declinedMovedMeals.insert(key)
    }

    private func leaveOut(_ request: GrocerySkipRequest, key: String, rowID: String) {
        leaveOut(request, keys: [key], rowID: rowID)
    }

    private func leaveOut(_ request: GrocerySkipRequest, keys: Set<String>, rowID: String) {
        change(rowID: rowID, keys: keys, holds: [ShoppingHold(request, keys: keys)]) {
            try await grocerySkips.skip(request, householdID: shopping.householdID)
        }
    }

    private func putBack(_ line: ShoppingExcludedLine, rowID: String) {
        resume(line.holdingSkips(in: grocerySkips.items), keys: [line.ingredientKey], rowID: rowID)
    }

    private func resume(_ skips: [GrocerySkip], keys: Set<String>, rowID: String) {
        guard !skips.isEmpty else { return }
        change(rowID: rowID, keys: keys) {
            for skip in skips {
                try await grocerySkips.resume(skipID: skip.id, householdID: shopping.householdID)
            }
        }
    }

    /// Back to the household's usual product for a meal's own line.
    private func useUsualProduct(_ line: ShoppingHandoffLine, rowID: String) {
        guard let key = ProductChangeOptions(choices: line.productChoices)?.usualKey else { return }
        change(rowID: rowID, keys: [key]) {
            try await shopping.deletePreference(ingredientKey: key)
        }
    }

    /// Runs a change, then re-matches at once so the totals and package counts show it.
    ///
    /// `holds` show the change on the list the moment it's tapped. They're taken back, with the
    /// reason in an alert, only when the change really fails or takes too long; and they stay
    /// through a pull to refresh until a match read after the change was saved comes back.
    private func change(
        rowID: String, keys: Set<String>, holds: [ShoppingHold] = [],
        _ body: @escaping @MainActor () async throws -> Void
    ) {
        guard !working.contains(rowID) else { return }
        working.insert(rowID)
        workingKeys.formUnion(keys)
        for hold in holds { shopping.addHold(hold) }
        Task {
            defer {
                working.remove(rowID)
                workingKeys.subtract(keys)
            }
            do {
                try await Self.withTimeout(seconds: Self.changeTimeout, body)
                for hold in holds { shopping.markSaved(hold.id) }
                handledSkipRevision = grocerySkips.revision
                await shopping.groceryDidChange(forgettingCountsFor: keys)
            } catch is CancellationError {
                for hold in holds { shopping.dropHold(hold.id) }
                return
            } catch {
                // Some of a meal's lines may have been saved before this one failed: put back
                // only what the server doesn't have, by reading it again.
                for hold in holds { shopping.dropHold(hold.id) }
                leaveOutError =
                    error is ChangeTimedOut
                    ? String(localized: "That’s taking too long. Check your connection and try again.")
                    : ShopErrors.message(for: error, households: households)
                if !holds.isEmpty {
                    handledSkipRevision = grocerySkips.revision
                    await shopping.groceryDidChange(forgettingCountsFor: keys)
                }
            }
        }
    }

    /// How long a tap may take before the row goes back and says so.
    private static let changeTimeout: Double = 30

    private struct ChangeTimedOut: Error {}

    @MainActor
    private static func withTimeout(
        seconds: Double, _ body: @escaping @MainActor () async throws -> Void
    ) async throws {
        var timedOut = false
        let work = Task { @MainActor in try await body() }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            timedOut = true
            work.cancel()
        }
        defer { timer.cancel() }
        do {
            try await work.value
        } catch {
            if timedOut { throw ChangeTimedOut() }
            throw error
        }
    }

    /// The week the export section's list is built for, and the plan it was built from.

    private func packagesBinding(for line: ShoppingHandoffLine) -> Binding<Int> {
        Binding(
            get: { shopping.packages(for: line) },
            set: { shopping.setPackages($0, for: line) })
    }
}

/// How a Shop row shares its width between its text and its buttons.
nonisolated enum ShopRowLayout {
    /// The narrowest column a row's text wraps in beside Choose Product. Below it the note goes
    /// under the name instead: on an iPhone a long note would wrap a word or two per line.
    static let minWrappingTextWidth: CGFloat = 260
    /// The narrowest column a phone row's name wraps in beside Choose Product: a word or two a line.
    static let minNameWidth: CGFloat = 80
    /// The most lines a phone row's name, or its amount, wraps to beside Choose Product. Past
    /// that the button goes on a line of its own under the text, which gets the row's width
    /// ("All-Purpose Flour" took 5 lines beside it on an iPhone SE, Hark's review, build 121).
    static let maxLinesBesideButton = 2
}

/// Lays out one text at the width it's given, and reports as its ideal width the narrowest
/// width that keeps it to `maxLines` lines. A `ViewThatFits` option built on it fits only when
/// the text gets that width, so the text never wraps past `maxLines` lines in it.
struct LineLimitedWidth: Layout {
    var maxLines: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let width = proposal.width ?? Self.narrowestWidth(of: text, maxLines: maxLines)
        return text.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }

    /// The narrowest width at which `text` takes `maxLines` lines or fewer, to the point.
    static func narrowestWidth(of text: LayoutSubview, maxLines: Int) -> CGFloat {
        let oneLine = text.sizeThatFits(.unspecified)
        guard oneLine.width > 0, oneLine.height > 0 else { return oneLine.width }
        // Half a line of slack: two lines are a little under twice one line's height.
        let tallest = oneLine.height * (CGFloat(maxLines) + 0.5)
        var low: CGFloat = 0
        var high = ceil(oneLine.width)
        while high - low > 1 {
            let mid = ((low + high) / 2).rounded(.down)
            if text.sizeThatFits(ProposedViewSize(width: mid, height: nil)).height <= tallest {
                high = mid
            } else {
                low = mid
            }
        }
        return high
    }
}

/// A line without a saved product: its name, amount and notes, then Choose Product and the
/// remove menu.
struct NeedsProductRow: View {
    let line: ShoppingExcludedLine
    let canChoose: Bool
    var mealNote: String? = nil
    var remove: ShopRemoveOptions? = nil
    let choose: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stacked
        } else {
            // Beside the text while every line of it fits on one line. A longer note ("1 for this
            // meal · Also in Chicken Penne al Limone") wraps beside the buttons while the text
            // still has a comfortable column, so the buttons stay on the right in line with the
            // other rows (Hark's review, build 123, iPad). Only a row too narrow for that puts
            // the buttons under the text, so the note never wraps into a narrow column (build
            // 122 round 4, iPhone SE).
            //
            // In every layout the buttons start level with the top of the name, so Choose Product
            // sits at the same place in each row of a card: centered beside a two-line row it sat
            // lower than beside a wrapped name (Hark's build 124 review, iPhone SE).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: DS.Space.m) {
                    details
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: DS.Space.s)
                    buttons(pushesRemove: false)
                }
                HStack(alignment: .top, spacing: DS.Space.m) {
                    details
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(
                            minWidth: ShopRowLayout.minWrappingTextWidth,
                            idealWidth: ShopRowLayout.minWrappingTextWidth,
                            maxWidth: .infinity, alignment: .leading)
                    buttons(pushesRemove: false)
                }
                // On a phone the note goes on lines of its own under the name, so the buttons
                // stay on the row beside the name like every other row (Hark's review, build
                // 121) and the note keeps the row's full width.
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    HStack(alignment: .top, spacing: DS.Space.m) {
                        // A long name ("Chicken Breast Strips") wraps beside the buttons too, up
                        // to two lines for the name and two for the amount. A row that would need
                        // more falls through to `stacked`, where the text has the row's width.
                        lineLimitedHead
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: ShopRowLayout.minNameWidth, maxWidth: .infinity, alignment: .leading)
                        buttons(pushesRemove: false)
                    }
                    // No width of its own: it wraps in whatever the row has, so this layout is
                    // picked whenever the name and buttons fit on one line.
                    notes
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .contain)
                stacked
            }
        }
    }

    /// The buttons under the text, at the row's trailing edge: Choose Product stays in the same
    /// column as in the rows beside it, not at the leading edge (Hark's build 124 review, iPhone
    /// SE: "Ground Beef" had it on the left under its amount, the rows above on the right).
    private var stacked: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            details
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DS.Space.m) {
                Spacer(minLength: 0)
                buttons(pushesRemove: false)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            head
            notes
        }
        .accessibilityElement(children: .combine)
    }

    /// The name and amount. The name's first line is what the tab bar's fade rests clear of
    /// (`dsRestText(.head)`), the amount and notes free to go on under it.
    private var head: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            Text(RecipeFormat.displayName(line.name))
            if !line.quantityText.isEmpty {
                Text(line.quantityText)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .dsRestText(.head, font: .body, inCombinedElement: true)
    }

    /// The name and amount beside the buttons on a phone, each wanting the width that keeps it
    /// to `ShopRowLayout.maxLinesBesideButton` lines.
    private var lineLimitedHead: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            LineLimitedWidth(maxLines: ShopRowLayout.maxLinesBesideButton) {
                Text(RecipeFormat.displayName(line.name))
            }
            if !line.quantityText.isEmpty {
                LineLimitedWidth(maxLines: ShopRowLayout.maxLinesBesideButton) {
                    Text(line.quantityText)
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
        }
        .dsRestText(.head, font: .body, inCombinedElement: true)
    }

    /// What else it's called and which meals it's for.
    private var notes: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            if let alsoCalled = ShopMealText.alsoCalled(line.alsoCalled) {
                Text(alsoCalled)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            if let mealNote {
                Text(mealNote)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Choose Product, then the remove menu; `pushesRemove` puts the menu at the trailing edge
    /// when the buttons have a line of their own.
    @ViewBuilder
    private func buttons(pushesRemove: Bool) -> some View {
        if canChoose {
            // Its own full width in every row: a long name never squeezes it smaller than
            // the others (build 121).
            Button("Choose Product", action: choose)
                .buttonStyle(.dsSecondary(.small))
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                .layoutPriority(1)
                .accessibilityLabel("Choose Product for \(line.name)")
        }
        if let remove {
            if pushesRemove {
                Spacer(minLength: 0)
            }
            ShopRemoveMenu(options: remove)
        }
    }
}

/// A line whose saved product is gone from Walmart, or couldn't be checked: it needs re-choosing
/// or leaving out before Walmart opens.
private struct NeedsDecisionRow: View {
    let line: ShoppingExcludedLine
    let canChoose: Bool
    var mealNote: String? = nil
    var remove: ShopRemoveOptions? = nil
    let rechoose: () -> Void
    let leaveOut: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(RecipeFormat.displayName(line.name))
                    .font(.headline)
                if let product = line.product {
                    Text(product.displayName)
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .strikethrough(line.reason == .productGone)
                }
                Label(
                    line.reason == .productGone ? "No longer on Walmart" : "Couldn’t check it on Walmart",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DS.Colors.warningText)
                if let alsoCalled = ShopMealText.alsoCalled(line.alsoCalled) {
                    Text(alsoCalled)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                if let mealNote {
                    Text(mealNote)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            .dsRestText(.head, font: .headline, inCombinedElement: true)
            .accessibilityElement(children: .combine)
            if canChoose {
                let layout =
                    dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.s))
                    : AnyLayout(HStackLayout(spacing: DS.Space.m))
                layout {
                    Button("Choose Another", action: rechoose)
                        .buttonStyle(.dsSecondary(.small))
                        .accessibilityLabel("Choose a different product for \(line.name)")
                    Button("Skip", action: leaveOut)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Skip \(line.name) this time")
                    if let remove {
                        Spacer(minLength: 0)
                        ShopRemoveMenu(options: remove)
                    }
                }
            }
        }
        .padding(.vertical, DS.Space.hairline)
    }
}

private struct ReadyLineRow: View {
    let line: ShoppingHandoffLine
    @Binding var packages: Int
    let canEdit: Bool
    /// The store matches products by name on its own page (Instacart): the row shows the
    /// amount, with no product, package count, or product to change.
    var listPage = false
    let changeProduct: () -> Void
    /// Opens the product to fix the package size a Check Amount warning is about.
    let fixPackageSize: (ShoppingPackageSizeFix) -> Void
    /// This meal's amount and the other meals that use it, under a meal.
    var mealNote: String? = nil
    /// Ways to take it off the list; `nil` when this member can't.
    var remove: ShopRemoveOptions? = nil
    /// Change Product for one meal or every recipe (`ProductChangeMenu`).
    var changeProductFor: ((ProductChangeOptions.Option) -> Void)? = nil
    var useUsualProduct: (() -> Void)? = nil
    /// The keys of the list's other lines, so a meal with a line of its own isn't offered here.
    var ownLines: Set<String> = []
    /// Opens the line's menu as an opaque card under (or over) its button (`DSMenuPopover`).
    let openMenu: (CGRect, [DSMenuItem]) -> Void

    /// Where the menu button is, in the window, for the card to open from.
    @State private var menuAnchor: CGRect = .zero
    /// What happens to what's left of it (build 124): the menu's Leftovers row.
    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?
    @Environment(HouseholdStore.self) private var households

    /// The warning's fix, when this member can make it.
    private var fix: ShoppingPackageSizeFix? {
        canEdit ? line.packageSizeFix : nil
    }

    private var productText: String {
        if listPage { return line.quantityText }
        let size = line.product.packageSize?.text ?? String(localized: "size unknown")
        return "\(line.product.displayName) · \(size)"
    }

    /// The API's coverage for its own count; after a change, what the new count adds.
    private var coverageText: String {
        if listPage { return "" }
        guard packages != line.packages else { return line.coverageText }
        if let size = line.product.packageSize {
            return String(localized: "\(packages) × \(size.text), changed from \(line.packages)")
        }
        return String(localized: "Changed from \(line.packages)")
    }

    /// The menu's rows: the package-size fix, Change Product, then the ways to take it off.
    private var menuItems: [DSMenuItem] {
        var items: [DSMenuItem] = []
        if canEdit, !listPage {
            if let fix {
                items.append(DSMenuItem(title: fix.title, systemImage: "ruler") { fixPackageSize(fix) })
            }
            if let options = ProductChangeOptions(choices: line.productChoices, ownLines: ownLines),
                let changeProductFor
            {
                items += ProductChangeMenu.items(options, choose: changeProductFor, useUsual: useUsualProduct)
            } else {
                items.append(
                    DSMenuItem(
                        title: String(localized: "Change Product"), systemImage: "arrow.triangle.2.circlepath",
                        action: changeProduct))
            }
        }
        if var remove {
            // A shared line offers to skip it for each meal its Change Product offers.
            if let options = ProductChangeOptions(choices: line.productChoices, ownLines: ownLines) {
                remove.lineMeals = options.meals
            }
            var more = remove.menuItems
            // Same As Another Item… is about what's bought, so it joins Change Product's group
            // with no gap: the whole menu fits a small iPhone (Hark's build 123 review, round 8).
            if !items.isEmpty, more[0].group == "", more[0].title == ShopRemoveOptions.sameAsTitle {
                more[0].group = nil
            } else if !items.isEmpty, more[0].group == nil {
                more[0].group = ""
            }
            items += more
        }
        if let leftovers, households.access?.can(.pantryEdit) == true {
            items = LeftoverMenu.joined(items, leftovers: LeftoverMenu.item(for: line.name, store: leftovers))
        }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                details
                Spacer(minLength: 0)
                if (canEdit && !listPage) || remove != nil {
                    // An opaque card, not the system menu: its glass let the green Open in Walmart
                    // button show through, so a row looked selected (Hark's build 123 review).
                    Button {
                        openMenu(menuAnchor, menuItems)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .imageScale(.large)
                            .frame(minWidth: 44, minHeight: 44)
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .global)
                            } action: { frame in
                                if frame != menuAnchor { menuAnchor = frame }
                            }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Options for \(line.name)")
                }
            }
            if line.checkAmount {
                if let fix {
                    // The warning is the way to fix it: a warning you can't act on is just noise.
                    Button {
                        fixPackageSize(fix)
                    } label: {
                        CheckAmountBadge(text: line.reasonText, action: fix.title)
                    }
                    .buttonStyle(.plain)
                } else {
                    CheckAmountBadge(text: line.reasonText, action: nil)
                }
            }
            // Flagged while cooking: a reminder, with the fix one tap away.
            if line.product.changeRequested {
                Button {
                    if canEdit { changeProduct() }
                } label: {
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Label("You wanted a different one. Tap to change it.", systemImage: "flag.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DS.Colors.warningText)
                        if !line.product.changeNote.isEmpty {
                            Text("Your note: \(line.product.changeNote)")
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .padding(.leading, 22)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canEdit)
            }
            // Softer than a gone product: it still goes in, and may come back.
            if line.mayBeUnavailable {
                Label(ShoppingText.mayBeUnavailable, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.warningText)
            } else if line.sentAnyway {
                Label(ShoppingText.sentAnyway, systemImage: "questionmark.circle")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            if listPage {
                // Instacart picks the size: nothing to count here.
            } else if canEdit {
                Stepper(value: $packages, in: ShoppingLimits.packages) {
                    Text(ShoppingText.packages(packages))
                        .font(.subheadline)
                }
                .accessibilityLabel("Packages of \(line.name)")
                .accessibilityValue(ShoppingText.packages(packages))
            } else {
                Text(ShoppingText.packages(packages))
                    .font(.subheadline)
            }
        }
        .padding(.vertical, DS.Space.hairline)
        .task(id: households.current?.household.id) {
            if let id = households.current?.household.id { await leftovers?.loadIfNeeded(householdID: id) }
        }
    }

    /// The name, product and count. With a fixable warning, tapping them fixes it too.
    @ViewBuilder
    private var details: some View {
        if let fix {
            Button {
                fixPackageSize(fix)
            } label: {
                detailsText
                    .foregroundStyle(Color.primary)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(fix.title)
        } else {
            detailsText
        }
    }

    private var detailsText: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            Text(RecipeFormat.displayName(line.name))
                .font(.headline)
            if !productText.isEmpty {
                Text(productText)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            // This meal's own product: "Just for Tacos".
            if let note = line.productChoices?.note, !listPage {
                Text(note)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.tint)
            }
            if let alsoCalled = ShopMealText.alsoCalled(line.alsoCalled) {
                Text(alsoCalled)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            if let mealNote {
                Text(mealNote)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            if !coverageText.isEmpty {
                Text(coverageText)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            // Sent before at a lower count: only the difference goes to Walmart.
            if line.sentPackages > 0, !listPage {
                Text(ShoppingText.cartStatus(sent: line.sentPackages, wanted: packages))
                    .font(.footnote)
                    .foregroundStyle(.tint)
            }
        }
        .dsRestText(.head, font: .headline, inCombinedElement: true)
        .accessibilityElement(children: .combine)
    }
}

/// A line bought with another meal, shown under this one with this meal's own amount.
private struct SharedLineRow: View {
    let row: ShopMealLayout.Row
    let detail: String
    let isWorking: Bool
    let remove: ShopRemoveOptions?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(RecipeFormat.displayName(row.name))
                if !row.quantityText.isEmpty {
                    Text(row.quantityText)
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                Label(detail, systemImage: "arrow.turn.down.right")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            .dsRestText(.head, font: .body, inCombinedElement: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if isWorking {
                ProgressView()
            } else if let remove {
                ShopRemoveMenu(options: remove)
            }
        }
    }
}

/// A line the household left out, struck through under the meal it was left out of.
private struct LeftOutShopRow: View {
    let row: ShopMealLayout.Row
    let text: String
    let canPutBack: Bool
    let isWorking: Bool
    /// Makes one of its other names its own item again; `nil` when this member can't.
    var notTheSame: ((SameItemName) -> Void)? = nil
    let putBack: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(RecipeFormat.displayName(row.name))
                    .strikethrough()
                    .foregroundStyle(DS.Colors.secondaryText)
                if !row.quantityText.isEmpty {
                    Text(row.quantityText)
                        .font(.subheadline)
                        .strikethrough()
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                if let alsoCalled = ShopMealText.alsoCalled(row.alsoCalled) {
                    Text(alsoCalled)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                // The icon in the name's column, not a list label's own icon column: indented
                // that way it sat out of line with the name above it (Hark's build 124 review).
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xxs) {
                    Image(systemName: "minus.circle")
                    Text(text)
                }
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .dsRestText(.head, font: .body, inCombinedElement: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(row.name), skipped. \(text)")
            Spacer(minLength: 0)
            if isWorking {
                ProgressView()
            } else {
                if canPutBack {
                    Button("Put Back", action: putBack)
                        .buttonStyle(.dsSecondary(.small))
                        .accessibilityLabel("Put \(row.name) Back")
                }
                if let notTheSame, !row.alsoCalled.isEmpty {
                    Menu {
                        ForEach(row.alsoCalled, id: \.linkID) { other in
                            Button("\(other.name) Isn’t the Same", systemImage: "arrow.uturn.backward") {
                                notTheSame(other)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .imageScale(.large)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Options for \(row.name)")
                }
            }
        }
    }
}

/// A component of a meal (a crema made from store ingredients): its name, and "Don't Make
/// This" for the whole of it, or Put Back when the meal doesn't make it.
private struct ShopComponentHeader: View {
    let component: ShopMealLayout.Component
    /// The household chose not to make it. Skipping each of its items doesn't count.
    let isNotMade: Bool
    let canEdit: Bool
    let isWorking: Bool
    let leaveOut: (GrocerySkipScope) -> Void
    let putBack: () -> Void

    private var status: String {
        if isNotMade { return String(localized: "Not making this") }
        if component.hasNothingToBuy { return String(localized: "Nothing to buy") }
        return String(localized: "Made from the items below")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            // The status sits under the name, not under the icon (Hark's build 122 round 5).
            Label {
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    Text(component.name)
                        .font(.subheadline.weight(.semibold))
                        .strikethrough(isNotMade)
                        .foregroundStyle(
                            isNotMade ? AnyShapeStyle(DS.Colors.secondaryText) : AnyShapeStyle(Color.primary))
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .dsRestText(.head, font: .subheadline.weight(.semibold), inCombinedElement: true)
            } icon: {
                Image(systemName: "square.stack.3d.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isNotMade ? AnyShapeStyle(DS.Colors.secondaryText) : AnyShapeStyle(Color.primary))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("shop.component.\(component.name)")
            Spacer(minLength: 0)
            if isWorking {
                ProgressView()
            } else if canEdit, isNotMade {
                Button("Put Back", action: putBack)
                    .buttonStyle(.dsSecondary(.small))
                    .accessibilityLabel("Make \(component.name) Again")
            } else if canEdit {
                Menu {
                    Section {
                        // A taste preference about this dish, so that's the first choice.
                        Button("This Dish, Always", systemImage: "fork.knife") { leaveOut(.recipe) }
                    } header: {
                        DSSectionHeader { Text("Don’t Make \(component.name)") }
                    }
                    Section {
                        Button("Never Make It", systemImage: "nosign", role: .destructive) { leaveOut(.always) }
                    }
                } label: {
                    // Secondary label gray, 4.5:1 on a row, not the light tinted mint (review 2).
                    Image(systemName: "minus.circle")
                        .imageScale(.large)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .frame(minWidth: DS.Size.tapTarget, minHeight: DS.Size.tapTarget)
                }
                .accessibilityLabel("Don’t Make \(component.name)")
            }
        }
    }
}

/// The question on a meal moved from a week whose groceries were already bought, with its two
/// answers (`MovedMealPrompt`).
private struct ShopMovedMealPrompt: View {
    let question: String
    let isWorking: Bool
    let yes: () -> Void
    let no: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Label(question, systemImage: "bag")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: DS.Space.s) {
                if isWorking {
                    ProgressView()
                } else {
                    Button("Yes, I have them", action: yes)
                        .buttonStyle(.dsPrimary(.small))
                        .accessibilityIdentifier("MovedMealHaveThem")
                    Button("No", action: no)
                        .buttonStyle(.dsSecondary(.small))
                        .accessibilityIdentifier("MovedMealNo")
                }
            }
        }
        .padding(.vertical, DS.Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("MovedMealPrompt")
    }
}

/// A meal's section header: its photo, when it has one, and its name.
private struct ShopMealHeader: View {
    let group: ShopMealLayout.Group

    var body: some View {
        HStack(spacing: DS.Space.sm) {
            if let image = group.meal?.imageURL.flatMap(URL.init(string:)) {
                RecipePhoto(url: image, aspectRatio: 1, pointWidth: 32, cornerRadius: DS.Radius.small)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            }
            Text(group.title)
                .foregroundStyle(DS.Colors.sectionHeaderText)
        }
    }
}

/// What "Remove" offers for a line under a meal: off the list (have it this week, always have it)
/// or out of the recipe ("Skip in Tacos", "Skip in Every Recipe"). The skip rows say "Skip in" so
/// they never read like Change Product's "Just for Tacos" and "Every Recipe" in the same menu
/// (Hark's build 123 review, round 9: two "Every Recipe" rows under "Skip It in the Recipe").
struct ShopRemoveOptions {
    /// The pantry staple "Always Have It" adds: in stock, by name, which the pantry matches to the
    /// catalog itself (a shop line's key isn't always a catalog ingredient ID).
    static func staple(name: String) -> NewPantryItem {
        NewPantryItem(name: name, status: .inStock, isStaple: true)
    }

    let name: String
    var mealName: String?
    /// Leaves it out of this meal only; `nil` when it can't be (a pairing, a shared batch).
    var justThisMeal: (() -> Void)?
    /// Leaves it out of one of the meals the line is bought for, by recipe ID: a shared line's
    /// Skip It offers each of them, as its Change Product does (Hark's build 123 review).
    var skipForMeal: ((String) -> Void)? = nil
    /// The meals a shared line is bought for, in plan order; empty for a line under one meal.
    var lineMeals: [ProductChangeOptions.Meal] = []
    var thisWeek: () -> Void
    /// Adds it to the pantry as a staple, so it stays off every list until it runs low.
    var alwaysHave: (() -> Void)? = nil
    var always: () -> Void
    /// Set for an item a member added: it's taken off the list, and nothing else is offered.
    var removeFromList: (() -> Void)? = nil
    /// Opens the picker to buy this as something already on the list or in the pantry.
    var sameAs: (() -> Void)? = nil
    /// Other names this item goes by, each of which can be made its own item again.
    var alsoCalled: [SameItemName] = []
    var notTheSame: ((SameItemName) -> Void)? = nil

    /// The "Always Have It" row's id, so the Leftovers row can join it (`LeftoverMenu.joined`).
    static let alwaysHaveIdentity = "have|always"

    /// The menu row that opens the Same As picker; the picker's title says the same.
    static let sameAsTitle = String(localized: "Same As Another Item…")

    /// The same rows as `ShopRemoveMenuItems`, for a line's opaque menu card (`DSMenuPopover`).
    var menuItems: [DSMenuItem] {
        if let removeFromList {
            return [
                DSMenuItem(
                    title: String(localized: "Remove from List"), systemImage: "trash", role: .destructive,
                    group: "", action: removeFromList)
            ]
        }
        var linked: [DSMenuItem] = []
        if let sameAs {
            linked.append(DSMenuItem(title: Self.sameAsTitle, systemImage: "link", action: sameAs))
        }
        if let notTheSame {
            for other in alsoCalled {
                linked.append(
                    DSMenuItem(
                        title: String(localized: "\(other.name) Isn’t the Same"), systemImage: "arrow.uturn.backward",
                        identity: "same|\(other.linkID)"
                    ) { notTheSame(other) })
            }
        }
        if !linked.isEmpty { linked[0].group = "" }
        var have = [
            DSMenuItem(
                title: String(localized: "Have It This Week"), systemImage: "checkmark.circle",
                group: String(localized: "Already Have It"), action: thisWeek)
        ]
        if let alwaysHave {
            have.append(
                DSMenuItem(
                    title: String(localized: "Always Have It"), systemImage: "cabinet",
                    identity: Self.alwaysHaveIdentity, action: alwaysHave))
        }
        var skip: [DSMenuItem] = []
        if let skipForMeal, lineMeals.count > 1 {
            for meal in lineMeals {
                skip.append(
                    DSMenuItem(
                        title: String(localized: "Skip in \(meal.name)"), systemImage: "fork.knife",
                        identity: "skip|meal|\(meal.recipeID)"
                    ) { skipForMeal(meal.recipeID) })
            }
        } else if let justThisMeal, let mealName {
            skip.append(
                DSMenuItem(
                    title: String(localized: "Skip in \(mealName)"), systemImage: "fork.knife",
                    identity: "skip|meal", action: justThisMeal))
        }
        skip.append(
            DSMenuItem(
                title: String(localized: "Skip in Every Recipe"), systemImage: "nosign", identity: "skip|every",
                action: always)
        )
        // No heading: each row says what it does.
        skip[0].group = ""
        return linked + have + skip
    }
}

private struct ShopRemoveMenuItems: View {
    let options: ShopRemoveOptions

    var body: some View {
        if let removeFromList = options.removeFromList {
            Button("Remove from List", systemImage: "trash", role: .destructive, action: removeFromList)
        } else {
            leaveOutItems
        }
    }

    @ViewBuilder
    private var leaveOutItems: some View {
        if options.sameAs != nil || !options.alsoCalled.isEmpty {
            Section {
                if let sameAs = options.sameAs {
                    Button(ShopRemoveOptions.sameAsTitle, systemImage: "link", action: sameAs)
                }
                if let notTheSame = options.notTheSame {
                    ForEach(options.alsoCalled, id: \.linkID) { other in
                        Button("\(other.name) Isn’t the Same", systemImage: "arrow.uturn.backward") {
                            notTheSame(other)
                        }
                    }
                }
            }
        }
        // Off the list only: the recipe still calls for it, with its amount.
        Section {
            Button("Have It This Week", systemImage: "checkmark.circle", action: options.thisWeek)
            if let alwaysHave = options.alwaysHave {
                Button("Always Have It", systemImage: "cabinet", action: alwaysHave)
            }
        } header: {
            DSSectionHeader { Text("Already Have It") }
        }
        // Out of the dish itself: crossed out in its steps too.
        Section {
            if let justThisMeal = options.justThisMeal, let meal = options.mealName {
                Button("Skip in \(meal)", systemImage: "fork.knife", action: justThisMeal)
            }
            Button("Skip in Every Recipe", systemImage: "nosign", action: options.always)
        }
    }
}

private struct ShopRemoveMenu: View {
    let options: ShopRemoveOptions

    var body: some View {
        Menu {
            ShopRemoveMenuItems(options: options)
        } label: {
            Image(systemName: "minus.circle")
                .imageScale(.large)
                .foregroundStyle(DS.Colors.secondaryText)
                .frame(minWidth: DS.Size.tapTarget, minHeight: DS.Size.tapTarget)
        }
        .accessibilityLabel("Remove \(options.name)")
    }
}

/// What this week's hand-off already put in the Walmart cart. Walmart's link only adds, so
/// these lines stay out of the next "Open in Walmart" unless their count goes up; a lower count
/// says what to remove in the Walmart app. "Send Again" and "Start Over" are for a cart the
/// member emptied.
private struct InWalmartCartSection: View {
    let proposal: ShoppingProposal
    let packages: (ShoppingHandoffLine) -> Binding<Int>
    let changeProduct: (ShoppingHandoffLine) -> Void

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households

    @State private var isConfirmingStartOver = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            if let errorMessage {
                FormErrorLabel(message: errorMessage)
            }
            ForEach(proposal.linesInCart) { line in
                InCartLineRow(
                    line: line, packages: packages(line), canEdit: shopping.canEdit, store: shopping.providerName,
                    listPage: shopping.opensListPage,
                    sendAgain: { run { try await shopping.sendAgain(line) } },
                    changeProduct: { changeProduct(line) })
            }
            ForEach(proposal.otherInCart) { line in
                OtherInCartRow(line: line)
            }
            if shopping.canEdit {
                Button("Start Over and Send Everything", systemImage: "arrow.counterclockwise") {
                    isConfirmingStartOver = true
                }
                .disabled(shopping.isResending || shopping.isCreatingHandoff)
                // Attached to the button: on iOS 26 the dialog is a popover anchored to it.
                .confirmationDialog(
                    "Send Everything Again?", isPresented: $isConfirmingStartOver, titleVisibility: .visible
                ) {
                    Button("Send Everything Again") {
                        run { try await shopping.startOverAndSendEverything() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(
                        "Only do this if your \(shopping.providerName) cart is empty. Every item is added again, so anything still in the cart would be doubled."
                    )
                }
            }
        } header: {
            DSSectionHeader {
                Text(shopping.opensListPage ? "Sent to \(shopping.providerName)" : "In \(shopping.providerName) Cart")
            }
        } footer: {
            DSSectionFooter {
                Text(
                    shopping.opensListPage
                        ? "Already sent to \(shopping.providerName), so sending again only adds what’s new. Once you mark the week ordered, the next list starts fresh."
                        : "Already in your \(shopping.providerName) cart, so sending again won’t add them twice. Once you mark the week ordered, the next list starts fresh."
                )
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            errorMessage = nil
            do {
                try await action()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

private struct InCartLineRow: View {
    let line: ShoppingHandoffLine
    @Binding var packages: Int
    let canEdit: Bool
    let store: String
    /// Sent to a list page (Instacart): it's on that list, with nothing to count or change.
    var listPage = false
    let sendAgain: () -> Void
    let changeProduct: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    Text(RecipeFormat.displayName(line.name))
                        .font(.headline)
                    if let detail = listPage
                        ? line.quantityText
                        : ShoppingProductLine.text(
                            product: line.product.displayName, itemName: RecipeFormat.displayName(line.name))
                    {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    Label(
                        listPage
                            ? String(localized: "On your \(store) list")
                            : ShoppingText.cartStatus(sent: line.sentPackages, wanted: packages, store: store),
                        systemImage: listPage ? "checklist" : "cart.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(
                        packages < line.sentPackages ? AnyShapeStyle(DS.Colors.warningText) : AnyShapeStyle(.tint))
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if canEdit {
                    Menu {
                        Button("Send Again", systemImage: "arrow.clockwise", action: sendAgain)
                        if !listPage {
                            Button(
                                "Change Product", systemImage: "arrow.triangle.2.circlepath", action: changeProduct)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .imageScale(.large)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Options for \(line.name)")
                    .accessibilityHint(
                        "Removed it from your \(store) cart? Send Again adds it back next time.")
                }
            }
            if canEdit, !listPage {
                Stepper(value: $packages, in: ShoppingLimits.packages) {
                    Text(ShoppingText.packages(packages))
                        .font(.subheadline)
                }
                .accessibilityLabel("Packages of \(line.name)")
                .accessibilityValue(ShoppingText.packages(packages))
            }
        }
        .padding(.vertical, DS.Space.hairline)
    }
}

private struct OtherInCartRow: View {
    let line: ShoppingSentLine

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            let name = line.name.isEmpty ? line.product.displayName : RecipeFormat.displayName(line.name)
            Text(name)
            if let product = ShoppingProductLine.text(product: line.product.displayName, itemName: name) {
                Text(product)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            Label(line.text, systemImage: line.removePackages > 0 ? "minus.circle" : "cart.fill")
                .font(.footnote)
                .foregroundStyle(
                    line.removePackages > 0
                        ? AnyShapeStyle(DS.Colors.warningText) : AnyShapeStyle(DS.Colors.secondaryText))
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CheckAmountBadge: View {
    let text: String?
    /// What tapping the warning does, shown under it; `nil` when it does nothing.
    let action: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Label("Check Amount", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, 3)
                .foregroundStyle(DS.Colors.warningText)
                .background(Color.orange.opacity(0.15), in: .capsule)
            if let text {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            if let action {
                Label(action, systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A label with its icon after the title, like a disclosure: "Add Package Size ›".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: DS.Space.xxs) {
            configuration.title
            configuration.icon
                .imageScale(.small)
                .accessibilityHidden(true)
        }
    }
}

private struct ExcludedLineRow: View {
    let line: ShoppingExcludedLine

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.hairline) {
            Text(line.name.isEmpty ? line.ingredientKey : RecipeFormat.displayName(line.name))
            Text(line.text)
                .font(.subheadline)
                .foregroundStyle(DS.Colors.secondaryText)
        }
        .foregroundStyle(Color.primary)
        .accessibilityElement(children: .combine)
    }
}

/// The week's order reminder, and the one control that silences it.
///
/// It appears from the household's order day until a member marks the week ordered, then
/// stays as a quiet confirmation with an undo — a mis-tap must not leave the household
/// un-remindable for the rest of the week. Nothing else marks a week: handing a list to
/// Walmart is not proof an order was placed.
private struct OrderReminderBanner: View {
    let reminder: OrderReminder

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(PlanStore.self) private var plans
    /// Optional so previews needn't supply one.
    @Environment(PushNotificationStore.self) private var push: PushNotificationStore?

    @State private var errorMessage: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Label(title, systemImage: reminder.ordered ? "checkmark.circle.fill" : "calendar.badge.clock")
                    .font(.headline)
                    .foregroundStyle(
                        reminder.ordered ? AnyShapeStyle(DS.Colors.secondaryText) : AnyShapeStyle(Color.primary))
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                if let errorMessage {
                    FormErrorLabel(message: errorMessage)
                        .font(.footnote)
                }
                if shopping.canEdit {
                    action
                }
                // Every member sees the reminder, but only the one who picked the order
                // day was asked about notifications; this asks the rest, on their tap.
                if !reminder.ordered, let push, push.authorization == .notDetermined {
                    Button("Notify Me on Order Day", systemImage: "bell.badge") {
                        Task { await push.requestAuthorizationIfNeeded() }
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                    .accessibilityHint("Asks to send a notification when it’s time to order.")
                }
            }
            .padding(.vertical, DS.Space.xxs)
        }
    }

    @ViewBuilder
    private var action: some View {
        if reminder.ordered {
            Button("Not Ordered Yet") { setOrdered(false) }
                .buttonStyle(.dsSecondary(.small))
                .disabled(shopping.isSettingOrdered)
                .accessibilityHint("Brings this week’s reminder back.")
        } else {
            Button("Mark as Ordered") { setOrdered(true) }
                .buttonStyle(.dsPrimary(.small))
                .disabled(shopping.isSettingOrdered)
                .accessibilityHint("Stops reminding you about this week.")
        }
    }

    private var title: String {
        reminder.ordered
            ? String(localized: "Ordered this week")
            : String(localized: "Time to order this week’s groceries")
    }

    private var summary: String {
        if reminder.ordered {
            return String(localized: "Marked ordered. No more reminders until next week.")
        }
        guard let day = reminder.orderDayName else {
            return String(localized: "Send your list to \(shopping.providerName), then mark the week ordered.")
        }
        return String(
            localized: "\(day) is your order day. Mark the week ordered once you’ve placed your order.")
    }

    private func setOrdered(_ ordered: Bool) {
        Task {
            errorMessage = nil
            do {
                try await shopping.setWeekOrdered(ordered)
                // Ordering finalizes the week on the server; show it.
                if ordered { await plans.reload() }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

private struct OpenHandoffBanner: View {
    let handoff: ShoppingHandoff
    let review: () -> Void

    @Environment(ShoppingStore.self) private var shopping

    /// Lines put away on the checklist aren't asked about again.
    private var pendingCount: Int {
        handoff.linesToReview(after: shopping.prepSession).count
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Label("Did You Order These?", systemImage: "shippingbox")
                    .font(.headline)
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                Button("Review Order", action: review)
                    .buttonStyle(.dsPrimary(.small))
            }
            .padding(.vertical, DS.Space.xxs)
        }
    }

    private var summary: String {
        let sent = handoff.createdAt.formatted(.relative(presentation: .named))
        return pendingCount == 1
            ? String(localized: "1 item went to \(shopping.providerName) \(sent). Add what you ordered to the pantry.")
            : String(
                localized:
                    "\(pendingCount) items went to \(shopping.providerName) \(sent). Add what you ordered to the pantry."
            )
    }
}

/// "Open in Walmart", then one button per remaining cart link, then the order question.
private struct ShopHandoffBar: View {
    let proposal: ShoppingProposal
    /// Opens the store to choose the lines with no product, when the bar offers it
    /// (`offersChoose`).
    var chooseProducts: (() -> Void)? = nil

    /// The bar's fade over the list: short and never solid, so the bar covers only its own
    /// height. The rest fade (`DSRestText.fade`) could turn up to 112 points of it solid, an
    /// opaque band (black in dark mode) that hid the first meal at rest (Merrill, build 124).
    static let fadeHeight: CGFloat = DS.Size.edgeFade

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(UsualsStore.self) private var usuals: UsualsStore?
    @Environment(\.appConfiguration) private var configuration

    @State private var errorMessage: String?
    /// The send waits for "Add your usuals?" to close, then goes.
    @State private var sendsAfterUsuals = false
    @State private var signInService = StoreSignInService()

    private var store: String { shopping.providerName }

    var body: some View {
        VStack(spacing: DS.Space.s) {
            if let message = errorMessage ?? shopping.linkError {
                FormErrorLabel(message: message)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !shopping.canEdit {
                Text("Your role can see this list but can’t send it to \(store).")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            } else if shopping.writesCart, !shopping.isSignedIn {
                // Fry's fills the cart itself, so it needs the household's sign-in first.
                Button(action: signIn) {
                    Group {
                        if shopping.isConnecting {
                            ProgressView()
                        } else {
                            Label("Sign In to \(store)", systemImage: "person.crop.circle")
                        }
                    }
                }
                .buttonStyle(.dsPrimary(fullWidth: true))
                .disabled(shopping.isConnecting)
                Text(
                    shopping.needsSignIn
                        ? "Your \(store) sign-in ran out. Sign in again, then send your list."
                        : "Sign in once so \(configuration.displayName) can fill your \(store) cart."
                )
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
            } else if let progress = shopping.weekLinkProgress, progress.openedCount > 0,
                let next = progress.nextIndex
            {
                Button {
                    Task { await shopping.openNextCartLink() }
                } label: {
                    Text("Next Cart Link (\(next + 1) of \(progress.total))")
                }
                .buttonStyle(.dsPrimary(fullWidth: true))
                Text("Each link adds more items to the same \(store) cart.")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            } else if let progress = shopping.weekLinkProgress, progress.isFinished, shopping.canConfirm,
                shopping.handoffToReview?.id == progress.handoff.id
            {
                Button {
                    shopping.reviewOpenHandoff()
                } label: {
                    Text("Did You Order These?")
                }
                .buttonStyle(.dsPrimary(fullWidth: true))
                if shopping.isEverythingInCart {
                    everythingInCart
                } else {
                    if shopping.opensListPage {
                        instacartButton
                    } else {
                        openButton(
                            title: shopping.writesCart
                                ? "Add New Items to \(store) Cart" : "Add New Items in \(store)"
                        )
                        .buttonStyle(.dsSecondary(fullWidth: true))
                    }
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            } else if Self.showsNothingNew(shopping: shopping, proposal: proposal) {
                // "Nothing to add": every line with a product was left out, or Walmart's link
                // would only add these a second time. What's left to choose is chosen here, the
                // button stacked over the note.
                if Self.offersChoose(shopping: shopping, proposal: proposal), let chooseProducts {
                    Button(action: chooseProducts) {
                        Label(
                            ShopHandoffText.chooseTitle(proposal.needsProduct.count, store: store),
                            systemImage: "cart.badge.plus")
                    }
                    .buttonStyle(.dsPrimary(fullWidth: true))
                }
                everythingInCart
            } else {
                if shopping.opensListPage {
                    instacartButton
                } else {
                    openButton(title: shopping.writesCart ? "Add to \(store) Cart" : "Open in \(store)")
                        .buttonStyle(.dsPrimary(fullWidth: true))
                }
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                if !proposal.needsDecision.isEmpty {
                    Label(decisionNote(proposal.needsDecision.count), systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.warningText)
                }
            }
            if proposal.affiliateTracked {
                Text(
                    ShoppingText.affiliateDisclosure(
                        proposal.affiliateDisclosure, appName: configuration.displayName)
                )
                .font(.caption)
                .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .multilineTextAlignment(.center)
        .padding(DS.Space.l)
        .dsReadableWidth()
        .background(DS.Colors.groupedBackground)
        .qaCover(.bar)
        // A row passing under the bar fades instead of being cut by a hard line; the list keeps
        // the same height clear at its end (Hark's review, build 122 round 4).
        .dsEdgeFade(.top, color: DS.Colors.groupedBackground, height: Self.fadeHeight)
        .onChange(of: usuals?.prompt == nil) { _, closed in
            guard closed, sendsAfterUsuals else { return }
            sendsAfterUsuals = false
            open()
        }
    }

    /// The bar has nothing new to send, only its note (`everythingInCart`): every line with a
    /// product was left out, or is already in the cart. The same order as `body`'s branches.
    @MainActor
    static func showsNothingNew(shopping: ShoppingStore, proposal: ShoppingProposal) -> Bool {
        guard shopping.canEdit, !(shopping.writesCart && !shopping.isSignedIn) else { return false }
        if let progress = shopping.weekLinkProgress, progress.openedCount > 0, progress.nextIndex != nil {
            return false
        }
        if let progress = shopping.weekLinkProgress, progress.isFinished, shopping.canConfirm,
            shopping.handoffToReview?.id == progress.handoff.id
        {
            return false
        }
        return (shopping.linkNotice != nil && proposal.lines.isEmpty && proposal.needsDecision.isEmpty)
            || (shopping.isEverythingInCart && proposal.needsDecision.isEmpty)
    }

    /// Whether the bar holds Choose N Products, over its note: only when that note is all it
    /// shows and lines still need a product. The list leaves its own button out then.
    @MainActor
    static func offersChoose(shopping: ShoppingStore, proposal: ShoppingProposal) -> Bool {
        guard shopping.proposalPhase == .loaded, !proposal.needsProduct.isEmpty else { return false }
        return showsNothingNew(shopping: shopping, proposal: proposal)
    }

    /// Nothing new to send. "Everything is already in your Walmart cart" only when nothing is
    /// left to choose either (Hark, build 122 round 5: it showed above "Choose 2 Products").
    private var everythingInCart: some View {
        Label(
            ShopHandoffText.nothingNewText(
                notice: shopping.linkNotice, needsProduct: proposal.needsProduct.count, store: store,
                listPage: shopping.opensListPage),
            systemImage: "checkmark.circle"
        )
        .font(.subheadline)
        .foregroundStyle(DS.Colors.secondaryText)
        .frame(maxWidth: .infinity)
    }

    /// Counts only what the link adds: lines already in the cart aren't sent again. Items still
    /// waiting for a product are named too, so the count agrees with "Choose 14 Products".
    private var summary: String {
        ShopHandoffText.summary(
            adding: shopping.linesToAdd.count, needsProduct: proposal.needsProduct.count, store: store,
            listPage: shopping.opensListPage, hasCart: proposal.cart != nil)
    }

    private func decisionNote(_ count: Int) -> String {
        count == 1
            ? String(localized: "Choose what to do with 1 item first.")
            : String(localized: "Choose what to do with \(count) items first.")
    }

    /// Instacart's own button, in its colors and words.
    private var instacartButton: some View {
        InstacartButton(isWorking: shopping.isCreatingHandoff, action: open)
            .disabled(shopping.isCreatingHandoff)
    }

    private func openButton(title: String) -> some View {
        Button(action: open) {
            Group {
                if let progress = shopping.checkProgress {
                    HStack(spacing: DS.Space.s) {
                        ProgressView()
                        Text(ShoppingText.checking(progress.done, of: progress.total))
                    }
                } else if shopping.isCreatingHandoff || shopping.isCheckingProducts {
                    ProgressView()
                } else {
                    Label(title, systemImage: "cart")
                }
            }
        }
        .disabled(shopping.isCreatingHandoff || shopping.isCheckingProducts)
    }

    private func signIn() {
        errorMessage = nil
        Task {
            do {
                try await shopping.signIn(using: signInService)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }

    private func open() {
        errorMessage = nil
        // Usuals not on the list yet are offered before the cart fills, once a week.
        if let usuals, let householdID = shopping.householdID, households.access?.can(.planEdit) == true,
            usuals.ask(week: shopping.week, householdID: householdID, from: .shop)
        {
            sendsAfterUsuals = true
            return
        }
        Task {
            do {
                try await shopping.openInWalmart()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// Previous and next week, the shown week's dates, and a jump to this week.
private struct ShopWeekSwitcher: View {
    @Environment(ShoppingStore.self) private var shopping

    var body: some View {
        let week = shopping.week
        HStack(spacing: DS.Space.m) {
            Button("Previous Week", systemImage: "chevron.left") {
                Task { await shopping.show(week: week.previous) }
            }
            .labelStyle(.iconOnly)
            Spacer(minLength: 0)
            VStack(spacing: DS.Space.xxs) {
                Text(week.rangeLabel(weekStartsOn: shopping.weekStartsOn))
                    .font(.headline)
                if let relative = relativeName(week) {
                    Text(relative)
                        .foregroundStyle(DS.Colors.secondaryText)
                } else {
                    Button("This Week") {
                        Task { await shopping.showCurrentWeek() }
                    }
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .contain)
            Spacer(minLength: 0)
            Button("Next Week", systemImage: "chevron.right") {
                Task { await shopping.show(week: week.next) }
            }
            .labelStyle(.iconOnly)
        }
        .font(.title3)
        .padding(.horizontal)
        .padding(.vertical, DS.Space.s)
    }

    private func relativeName(_ week: ISOWeek) -> LocalizedStringKey? {
        let current = shopping.currentWeek
        switch week {
        case current: return "This Week"
        case current.next: return "Next Week"
        case current.previous: return "Last Week"
        default: return nil
        }
    }
}

/// Which of the household's stores the shown week shops at. Each store keeps its own saved
/// products and cart, so switching back and forth loses nothing.
private struct ShopTripStorePicker: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households

    @State private var isSwitching = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: DS.Space.xxs) {
            Menu {
                Picker("Store", selection: selection) {
                    ForEach(shopping.setUpStores) { store in
                        Text(
                            store.isDefault
                                ? "\(shopping.name(of: store.provider)) (Default)" : shopping.name(of: store.provider)
                        )
                        .tag(store.provider)
                    }
                }
            } label: {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: "storefront")
                        .accessibilityHidden(true)
                    Text("Shopping at \(shopping.providerName)")
                    if isSwitching {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .accessibilityHidden(true)
                    }
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 32)
            }
            .disabled(!shopping.canEdit || isSwitching)
            .accessibilityHint("Picks the store for this week")
            if shopping.tripPickIsPending {
                Text("Saves when you’re back online.")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.errorText)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, DS.Space.s)
    }

    private var selection: Binding<String> {
        Binding(
            get: { shopping.provider },
            set: { provider in switchStore(to: provider) })
    }

    private func switchStore(to provider: String) {
        Task {
            isSwitching = true
            defer { isSwitching = false }
            errorMessage = nil
            do {
                try await shopping.shop(at: provider)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

#Preview("Matched") {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        ShopView()
    }
    .environment(HouseholdPreviewData.store(session: session))
    .environment(PlusStore(session: session, api: nil, purchaser: StoreKitPlusPurchaser()))
    .environment(ShopPreviewData.store(session: session))
}

#Preview("First run") {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        ShopView()
    }
    .environment(HouseholdPreviewData.store(session: session))
    .environment(PlusStore(session: session, api: nil, purchaser: StoreKitPlusPurchaser()))
    .environment(ShopPreviewData.store(session: session, configured: false))
}

/// A Shop line's open menu: its rows, and its button's frame in the window.
struct ShopRowMenu {
    let anchor: CGRect
    let items: [DSMenuItem]
}

/// The lines handed to Choose in Walmart.
struct WalmartChoices: Identifiable {
    let id = UUID()
    let items: [WalmartChooser.Item]
}

/// The item "Same As Another Item…" was opened for.
struct SameItemTarget: Identifiable, Hashable {
    let key: String
    let name: String
    /// Names it already goes by, which aren't offered again.
    let alsoCalled: [String]
    let rowID: String

    var id: String { key }
}

/// Picks what an item is the same as: this week's other items, then past weeks', then the
/// pantry's, searchable. This week's list and the pantry show at once; past weeks join when the
/// API answers.
private struct SameItemSheet: View {
    let target: SameItemTarget
    /// Every choice, given what the API offered.
    let choices: ([SameItemChoice]) -> [SameItemChoice]
    let loadOffered: () async -> [SameItemChoice]
    let pick: (SameItemChoice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var offered: [SameItemChoice] = []
    @State private var isLoading = true

    var body: some View {
        let all = choices(offered)
        let shown = SameItemChoice.filter(all, by: query)
        NavigationStack {
            List {
                Section {
                    ForEach(shown) { choice in
                        Button {
                            pick(choice)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                                Text(choice.name)
                                    .foregroundStyle(Color.primary)
                                Text(choice.detail)
                                    .font(.footnote)
                                    // Not `.secondary`: inside a button that takes the tint.
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityHint(choice.hint(for: target.name))
                    }
                } footer: {
                    DSSectionFooter {
                        Text(SameItemChoice.footer(for: target.name))
                    }
                }
            }
            .overlay {
                if shown.isEmpty {
                    if isLoading {
                        ProgressView()
                    } else {
                        ContentUnavailableView(
                            all.isEmpty ? "Nothing to Pick" : "No Matches",
                            systemImage: "magnifyingglass",
                            description: Text(
                                all.isEmpty
                                    ? "Nothing else is on your lists or in your pantry."
                                    : "Try another name."))
                    }
                }
            }
            .task {
                offered = await loadOffered()
                isLoading = false
            }
            // On iPad the field sits under the title, and there iOS fades it as the list moves
            // under the bar: at rest its "Search" showed at about 1.1:1 (Hark's build 123 review,
            // round 10, item 4). Always shown, it's drawn in the system's own colors.
            .searchable(text: $query, placement: Self.searchPlacement, prompt: "Search")
            // The list starts just under the field: the list's own top margin left about 50
            // empty points under it on the iPad (Hark's build 124 review).
            .contentMargins(.top, Self.listTopMargin, for: .scrollContent)
            .environment(\.defaultMinListHeaderHeight, Self.listTopMargin == nil ? nil : 0)
            .navigationTitle(SameItemChoice.pickerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        // Full height, so the search field shows without dragging the sheet up first.
        .presentationDetents([.large])
    }

    /// The space over the first row: small under the iPad's field, the system's own on iPhone,
    /// where the field is at the bottom.
    @MainActor static var listTopMargin: CGFloat? {
        UIDevice.current.userInterfaceIdiom == .pad ? DS.Space.s : nil
    }

    /// Under the title, always shown, on iPad; where iOS puts it (the bottom) on iPhone.
    @MainActor private static var searchPlacement: SearchFieldPlacement {
        UIDevice.current.userInterfaceIdiom == .pad ? .navigationBarDrawer(displayMode: .always) : .automatic
    }
}

/// The one name for what the household isn't buying this week, on Shop and the grocery list.
nonisolated enum ShopSkippedText {
    /// "Skipped Items", or "Skipped Items (6)" over a list of them.
    static func title(count: Int?) -> String {
        guard let count, count > 0 else { return String(localized: "Skipped Items") }
        return String(localized: "Skipped Items (\(count))")
    }
}

/// The words under the Shop tab's send button.
enum ShopHandoffText {
    /// "Adds 1 item to your Walmart cart. You check out in Walmart.", and when lines still need
    /// a product, a second sentence that counts them, so the bar and "Choose 14 Products" agree
    /// (build 121, review 2).
    static func summary(adding count: Int, needsProduct: Int, store: String, listPage: Bool, hasCart: Bool)
        -> String
    {
        let first: String
        if listPage {
            if hasCart {
                first =
                    count == 1
                    ? String(localized: "Sends 1 new item to \(store). What you sent before isn’t sent again.")
                    : String(
                        localized: "Sends \(count) new items to \(store). What you sent before isn’t sent again.")
            } else {
                first =
                    count == 1
                    ? String(localized: "Sends 1 item to \(store). You pick the store and check out there.")
                    : String(localized: "Sends \(count) items to \(store). You pick the store and check out there.")
            }
        } else if hasCart {
            first =
                count == 1
                ? String(localized: "Adds 1 new item to your \(store) cart. What’s already there isn’t added again.")
                : String(
                    localized: "Adds \(count) new items to your \(store) cart. What’s already there isn’t added again.")
        } else {
            first =
                count == 1
                ? String(localized: "Adds 1 item to your \(store) cart. You check out in \(store).")
                : String(localized: "Adds \(count) items to your \(store) cart. You check out in \(store).")
        }
        guard needsProduct > 0 else { return first }
        return first + " " + chooseMore(needsProduct)
    }

    /// The bar's line when a link would add nothing new. "Everything is already in your Walmart
    /// cart" only when no item still needs a product; with some left it says what's in the cart
    /// and counts the rest, so it agrees with "Choose 2 Products" above it (Hark, build 122
    /// round 5). Another notice ("Nothing to add to your cart…") is shown as it is.
    static func nothingNewText(notice: String?, needsProduct: Int, store: String, listPage: Bool) -> String {
        let everything = ShoppingText.everythingInCart(in: store, listPage: listPage)
        if let notice, notice != everything { return notice }
        guard needsProduct > 0 else { return everything }
        let picked =
            listPage
            ? String(localized: "What you picked is on your \(store) list.")
            : String(localized: "What you picked is in your \(store) cart.")
        return picked + " " + chooseMore(needsProduct)
    }

    /// The button that opens the store to choose a product for each line without one.
    static func chooseTitle(_ count: Int, store: String) -> String {
        count == 1
            ? String(localized: "Choose 1 Product in \(store)")
            : String(localized: "Choose \(count) Products in \(store)")
    }

    private static func chooseMore(_ count: Int) -> String {
        count == 1
            ? String(localized: "Choose a product for 1 more to add it too.")
            : String(localized: "Choose products for \(count) more to add them too.")
    }
}
