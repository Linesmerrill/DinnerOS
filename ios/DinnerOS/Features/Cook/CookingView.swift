import SwiftUI

/// A dish on the cooking screen's switcher: one of the week's meals.
struct CookMeal: Identifiable, Hashable {
    let id: String
    let recipeID: String
    let name: String
    let imageURL: URL?
    /// "Tuesday", or `nil` for a meal with no day.
    let dayText: String?
    let servings: Int?
    /// The meal's protein swaps, so the steps name what's being cooked.
    var swaps: [PlanEntryCustomization] = []
    /// The week it's planned in, so what's skipped just this once is left out of the steps.
    var week: ISOWeek? = nil
}

/// The screen for cooking: the ingredients as a checklist and the steps side by side on an iPad,
/// or as tabs on a phone. It only reads the recipe; nothing here changes the plan or the recipe.
/// The switcher at the top left moves between the week's dishes without losing what was ticked.
struct CookingView: View {
    let meals: [CookMeal]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(RecipeLibrary.self) private var library
    @Environment(HouseholdStore.self) private var households
    @Environment(ShoppingStore.self) private var shopping

    @State private var recipeID: String
    @State private var session = CookSession()
    @State private var dishes: [String: CookDish] = [:]
    @State private var loadError: String?
    @State private var tab: CookTab = .ingredients
    @State private var showsSwitcher = false
    @State private var timers = CookTimers()
    /// Shares ticks, the current step, and timers with the household's other devices.
    @State private var sync: CookSync?
    /// A time tapped in a step, waiting to be adjusted and started.
    @State private var timerRequest: CookTimerRequest?
    @State private var confirmsLeaving = false
    @State private var showsLayout = false
    @AppStorage("cook.ingredientLayout") private var layout: CookIngredientLayout = .byStep
    /// Step by Step or Recipe Card, as last picked on this device; empty until a pick
    /// (`CookStepsView.resolve`).
    @AppStorage(CookStepsView.storageKey) private var savedStepsView = ""
    @AppStorage(RecipeCardTextSize.storageKey) private var cardTextSize: RecipeCardTextSize = .standard
    @AppStorage("cook.cardShowsPhotos") private var cardShowsPhotos = true
    /// The app's Appearance, picked here from the card's Aa menu as well as in Household.
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.device.rawValue
    /// The recipe card's pinch zoom: 1 fits the screen.
    @State private var cardZoom: CGFloat = 1
    /// The screen's size, which picks the view on an iPad until the person picks one.
    @State private var screenSize = CGSize.zero
    /// The walkthrough shows once, the first time the cooking screen opens.
    @AppStorage("cook.hasSeenWelcome") private var hasSeenWelcome = false
    @State private var showsWelcome = false
    /// The screen's safe area, which shows iPhone Duo's cover-screen button column.
    @State private var safeArea = EdgeInsets()
    /// The fades under the bar on the iPad's two panes and under the phone's picker: a row tall
    /// once rows scroll under them (`DSEdgeFade.height(scrolledUnder:)`).
    @State private var ingredientsFade = DS.Size.edgeFade
    @State private var stepsFade = DS.Size.edgeFade
    @State private var tabFade = DS.Size.edgeFade
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(start: CookMeal, meals: [CookMeal]) {
        self.meals = meals.contains { $0.recipeID == start.recipeID } ? meals : [start] + meals
        _recipeID = State(initialValue: start.recipeID)
    }

    private var meal: CookMeal? { meals.first { $0.recipeID == recipeID } }
    private var dish: CookDish? { dishes[recipeID] }

    var body: some View {
        NavigationStack {
            content
                .navigationBarTitleDisplayMode(.inline)
                // A phone on its side: the card's slim top bar holds these buttons, and the bar is
                // hidden, so the steps get its height too.
                .toolbar(slimCardBar ? .hidden : .automatic, for: .navigationBar)
                .toolbar {
                    if !slimCardBar {
                        barItems
                    }
                }
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        guard let request = CookTimerText.request(from: url) else { return .systemAction }
                        timerRequest = request
                        return .handled
                    }
                )
                .confirmationDialog(
                    timers.runningCount == 1
                        ? "A timer is still running." : "\(timers.runningCount) timers are still running.",
                    isPresented: $confirmsLeaving, titleVisibility: .visible
                ) {
                    Button("Stop Timers and Leave", role: .destructive) {
                        timers.removeAll()
                        leave()
                    }
                    Button("Keep Cooking", role: .cancel) {}
                }
        }
        .offlineBanner()
        .onGeometryChange(for: EdgeInsets.self) {
            $0.safeAreaInsets
        } action: {
            safeArea = $0
        }
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            screenSize = $0
        }
        .task(id: recipeID) {
            if let seeded = QATimerSeed.count {
                // A UI test's timers, already running, and kept off the household's sync.
                if timers.timers.isEmpty {
                    for i in 0..<seeded { timers.start(label: "Timer \(i + 1)", seconds: 1200 + i * 60) }
                }
            } else if sync == nil {
                sync = CookSync(library: library, session: session, timers: timers)
            }
            sync?.follow(recipe: recipeID)
            await load()
        }
        .onAppear { if !hasSeenWelcome { showsWelcome = true } }
        .dsSheet(isPresented: $showsWelcome, onDismiss: { hasSeenWelcome = true }) {
            CookWelcome { showsWelcome = false }
        }
        // The saved products, so an ingredient can be flagged from here.
        .task { if shopping.preferences.isEmpty { await shopping.loadPreferences() } }
        // The screen stays on while cooking; hands are busy.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            sync?.stop()
            PhoneOrientation.allowLandscape(false)
        }
        // A phone turns on its side only on the recipe card; Step by Step turns it upright again.
        .onChange(of: stepsView == .card, initial: true) { _, card in
            PhoneOrientation.allowLandscape(card)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let dish {
            if stepsView == .card {
                recipeCard(dish)
            } else if sizeClass == .regular {
                sideBySide(dish)
            } else {
                tabs(dish)
            }
        } else if let loadError {
            ContentUnavailableView {
                Label("Couldn’t Load the Recipe", systemImage: "wifi.exclamationmark")
            } description: {
                Text(loadError)
            } actions: {
                Button("Try Again") { Task { await load() } }
                    .buttonStyle(.dsTextLink)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The bar's buttons.
    @ToolbarContentBuilder
    private var barItems: some ToolbarContent {
        // No title in the bar: a dish's name didn't fit beside the buttons and was cut
        // short ("Street Cart-St..."). It heads the page instead, on up to two lines.
        ToolbarItem(placement: .topBarLeading) { switcherButton }
        ToolbarItem(placement: .topBarLeading) { layoutButton }
        // The way between the two views. Only an iPad shows it in the bar; a phone
        // has it in the layout menu, since the card is made for a big screen.
        if isPad {
            ToolbarItem(placement: .principal) { stepsViewPicker }
        }
        if stepsView == .card {
            ToolbarItem(placement: .primaryAction) { cardSettings }
        }
        ToolbarItem(placement: .topBarLeading) { helpButton }
        // On iPhone Duo's cover screen the top bar hides as the page scrolls, taking
        // Done with it, so Done sits beside the dish's name there instead (build 122). The
        // recipe card has no such spot, so it keeps Done in the bar (build 142: the Duo's card
        // had no way out).
        if !hasSideColumn || stepsView == .card {
            ToolbarItem(placement: .confirmationAction) { doneButton }
        }
    }

    /// Whether the recipe card shows on a phone on its side, where its slim top bar takes the
    /// place of the screen's bar (build 142).
    private var slimCardBar: Bool {
        stepsView == .card && dish != nil
            && RecipeCardFit.slimTopBar(isPhone: !isPad, width: screenSize.width, height: screenSize.height)
    }

    /// The help button, in the bar or in the card's slim top bar.
    private var helpButton: some View {
        Button {
            showsWelcome = true
        } label: {
            Image(systemName: "questionmark.circle")
        }
        .accessibilityLabel("How the Cooking Screen Works")
    }

    /// iPhone Duo's cover screen: the bar's buttons sit in a column beside the page
    /// (`StartCookingPlacement`).
    private var hasSideColumn: Bool {
        StartCookingPlacement.resolve(horizontal: sizeClass, vertical: verticalSizeClass, safeArea: safeArea)
            == .bottomRow
    }

    private var doneButton: some View {
        Button("Done") {
            if timers.runningCount > 0 { confirmsLeaving = true } else { leave() }
        }
    }

    /// Closes the cooking screen, upright first on a phone, so the screen under it never shows on
    /// its side.
    private func leave() {
        PhoneOrientation.allowLandscape(false)
        dismiss()
    }

    // MARK: Layouts

    /// iPad: ingredients on the left, steps on the right, each scrolling on its own.
    private func sideBySide(_ dish: CookDish) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Space.xxl) {
                        CookHeader(dish: dish)
                        CookIngredientList(dish: dish, session: session, layout: layout)
                        CookNotesEditor(recipeID: dish.recipe.id)
                    }
                    .padding(DS.Space.xxl)
                    // Clear of the fade under the bar, so the first row starts whole.
                    .padding(.top, DS.Size.edgeFade - DS.Space.xxl)
                    // Room at the end, so the last row rests whole when the list stops there.
                    .padding(.bottom, DS.Size.listEndRoom)
                    .dsRowsContent()
                }
                // Rows fade out whole before they reach the bar, never cut in half; a pane that
                // stops on a half-faded row moves to show it whole.
                .dsRowsFadeAtTopEdge()
                // Rows fade out under the bar's buttons instead of being cut at its edge, over a
                // whole row once they scroll under it (Hark's review, build 122 item 1e).
                .onScrollGeometryChange(for: CGFloat.self, of: Self.scrolledUnder) { _, fade in
                    if fade != ingredientsFade { ingredientsFade = fade }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .idle { Self.rest(&ingredientsFade) }
                }
                .dsTopBarEdge(color: DS.Colors.surface, height: ingredientsFade)
                .frame(width: max(320, geometry.size.width * 0.38))
                .background(DS.Colors.surface)
                Divider()
                ScrollView {
                    stepList(dish)
                        .padding(DS.Space.xxl)
                        .padding(.top, DS.Size.edgeFade - DS.Space.xxl)
                        .padding(.bottom, DS.Size.listEndRoom)
                        .dsRowsContent()
                }
                .dsRowsFadeAtTopEdge()
                .onScrollGeometryChange(for: CGFloat.self, of: Self.scrolledUnder) { _, fade in
                    if fade != stepsFade { stepsFade = fade }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .idle { Self.rest(&stepsFade) }
                }
                .dsTopBarEdge(color: DS.Colors.background, height: stepsFade)
                // Timers float above the steps and never move them (issue 5).
                .overlay { TimerTray(timers: timers) }
            }
        }
    }

    private func stepList(_ dish: CookDish) -> some View {
        CookStepList(
            dish: dish, session: session, timerRequest: $timerRequest,
            timerLabel: { timerLabel(step: $0, dish: dish) },
            startTimer: { request, seconds in
                timers.start(
                    label: request.subject ?? timerLabel(step: request.step, dish: dish), seconds: seconds,
                    key: "\(dish.recipe.name)|\(request.id)")
                timerRequest = nil
            })
    }

    /// "Step 2", with the dish's name when the week has more than one to cook.
    private func timerLabel(step: Int, dish: CookDish) -> String {
        meals.count > 1 ? String(localized: "Step \(step), \(dish.recipe.name)") : String(localized: "Step \(step)")
    }

    /// Phone: the dish's name, then one tab at a time.
    private func tabs(_ dish: CookDish) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                CookTitle(name: dish.recipe.name)
                if hasSideColumn {
                    doneButton
                        .buttonStyle(.dsSecondary(.small))
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.xs)
            Picker("Show", selection: $tab) {
                ForEach(CookTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, DS.Space.s)
            .background(DS.Colors.background)
            // Rows fade out under the pinned title and picker instead of being cut at the edge.
            .dsEdgeFade(.bottom, color: DS.Colors.background, height: tabFade)
            .zIndex(1)
            ScrollView {
                Group {
                    switch tab {
                    case .ingredients:
                        VStack(alignment: .leading, spacing: DS.Space.xl) {
                            CookHeader(dish: dish, showsName: false)
                            CookIngredientList(dish: dish, session: session, layout: layout)
                        }
                    case .steps:
                        stepList(dish)
                    case .notes:
                        CookNotesEditor(recipeID: dish.recipe.id)
                    }
                }
                .padding(DS.Space.l)
                // Clear of the fade at the top, so the first row starts whole.
                .padding(.top, DS.Size.edgeFade - DS.Space.l)
                // Room at the end, so the last row rests whole when the list stops there.
                .padding(.bottom, DS.Size.listEndRoom)
                .dsRowsContent()
            }
            // Rows fade out whole before they reach the pinned picker, never cut in half (Hark's
            // review, build 122 round 5: "½ cup Jasmine Rice" on the Duo).
            .dsRowsFadeAtTopEdge()
            .onScrollGeometryChange(for: CGFloat.self, of: Self.scrolledUnder) { _, fade in
                if fade != tabFade { tabFade = fade }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .idle { Self.rest(&tabFade) }
            }
            .overlay { TimerTray(timers: timers) }
        }
    }

    /// A pane that has stopped: its fade goes back to its resting height, so nothing on screen
    /// rests half faded (Hark's review, build 122 round 5). It grows again once the pane moves.
    private static func rest(_ fade: inout CGFloat) {
        guard fade != DS.Size.edgeFade else { return }
        withAnimation(.snappy) { fade = DS.Size.edgeFade }
    }

    /// A pane's fade under its bar, from how far its rows have scrolled up under it.
    private static func scrolledUnder(_ geometry: ScrollGeometry) -> CGFloat {
        DSEdgeFade.height(scrolledUnder: geometry.contentOffset.y + geometry.contentInsets.top)
    }

    // MARK: Recipe card

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var stepsView: CookStepsView {
        CookStepsView.resolve(saved: savedStepsView, isPad: isPad, size: screenSize)
    }

    private var stepsViewBinding: Binding<CookStepsView> {
        Binding(
            get: { stepsView },
            set: { picked in
                withAnimation(.snappy(duration: 0.2)) { savedStepsView = picked.rawValue }
            })
    }

    private var stepsViewPicker: some View {
        Picker("Show Steps", selection: stepsViewBinding) {
            ForEach(CookStepsView.allCases) { view in
                Text(view.title).tag(view)
            }
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }

    /// Text size, photos, light or dark, and a way back from a zoom.
    private var cardSettings: some View {
        Menu {
            Picker("Text Size", selection: $cardTextSize) {
                Text("Smaller").tag(RecipeCardTextSize.smaller)
                Text("Default").tag(RecipeCardTextSize.standard)
                Text("Larger").tag(RecipeCardTextSize.larger)
                Text("Largest").tag(RecipeCardTextSize.largest)
            }
            Toggle("Show Photos", isOn: $cardShowsPhotos)
            // The whole app's setting, as in Household: a card on the counter at night may want
            // dark, and in the day its paper (issue 3).
            // Three buttons, not a Picker: in this menu a Picker's last choice, Dark, did nothing
            // when tapped (build 145's QA). Each writes the app's one Appearance setting.
            Section("Appearance") {
                ForEach(AppAppearance.allCases) { choice in
                    Button {
                        appearance = choice.rawValue
                    } label: {
                        if AppAppearance(stored: appearance) == choice {
                            Label(choice.title, systemImage: "checkmark")
                        } else {
                            Text(choice.title)
                        }
                    }
                    .accessibilityAddTraits(AppAppearance(stored: appearance) == choice ? .isSelected : [])
                }
            }
            if cardZoom != 1 {
                Button("Fit to Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
                    withAnimation(.snappy) { cardZoom = 1 }
                }
            }
        } label: {
            Image(systemName: "textformat.size")
        }
        .accessibilityLabel("Card Settings")
    }

    private func recipeCard(_ dish: CookDish) -> some View {
        RecipeCardView(
            dish: dish, session: session, layout: layout, textSize: cardTextSize,
            showsPhotos: cardShowsPhotos,
            zoom: $cardZoom, timerRequest: $timerRequest,
            barLeading: AnyView(
                HStack(spacing: DS.Space.s) {
                    switcherButton
                    layoutButton
                    helpButton
                }),
            barTrailing: AnyView(
                HStack(spacing: DS.Space.m) {
                    cardSettings
                    doneButton
                }),
            // Over the card, under a phone's slim top bar, and never in the card's layout: a
            // timer used to take room from the grid and shrink its text (issue 5).
            floating: AnyView(TimerTray(timers: timers)),
            timerLabel: { timerLabel(step: $0, dish: dish) },
            startTimer: { request, seconds in
                timers.start(
                    label: request.subject ?? timerLabel(step: request.step, dish: dish), seconds: seconds,
                    key: "\(dish.recipe.name)|\(request.id)")
                timerRequest = nil
            }
        )
        .background(DS.Colors.cardPaper)
        .overlay(alignment: .bottomLeading) {
            if cardZoom != 1 {
                Button("Fit to Screen") {
                    withAnimation(.snappy) { cardZoom = 1 }
                }
                .buttonStyle(.dsSecondary(.small))
                .padding(DS.Space.xl)
            }
        }
    }

    // MARK: Layout

    private var layoutButton: some View {
        Button {
            showsLayout = true
        } label: {
            Image(systemName: "list.bullet.indent")
        }
        .accessibilityLabel("Ingredient Layout")
        .popover(isPresented: $showsLayout) {
            // A phone picks the recipe card here; an iPad has it in the bar.
            CookLayoutPicker(layout: $layout, stepsView: isPad ? nil : stepsViewBinding)
                .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: Switcher

    private var switcherButton: some View {
        Button {
            showsSwitcher = true
        } label: {
            Image(systemName: "rectangle.on.rectangle")
        }
        .accessibilityLabel("Switch Dish")
        .popover(isPresented: $showsSwitcher) {
            CookSwitcher(meals: meals, selected: recipeID) { picked in
                recipeID = picked.recipeID
                showsSwitcher = false
            }
            .frame(minWidth: 320, idealWidth: 360, minHeight: min(560, CGFloat(meals.count) * 80 + 90))
            .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: Loading

    private func load() async {
        let id = recipeID
        guard dishes[id] == nil else { return }
        loadError = nil
        do {
            let recipe: Recipe
            if let cached = library.cachedRecipe(id: id) {
                recipe = cached
            } else {
                recipe = try await library.recipe(id: id, reload: false)
            }
            let meal = meals.first { $0.recipeID == id }
            let servings =
                meal?.servings
                ?? recipe.preferredServings(householdDefault: households.current?.household.defaultServings)
            let instructions = try? await library.instructions(
                recipeID: id, servings: servings, swaps: meal?.swaps ?? [], week: meal?.week)
            dishes[id] = CookDish(recipe: recipe, servings: servings, instructions: instructions)
        } catch is CancellationError {
            return
        } catch {
            loadError = HouseholdStore.message(for: error)
        }
    }
}

/// A recipe loaded for cooking, at the serving size being cooked.
struct CookDish {
    let recipe: Recipe
    let servings: Int?
    let instructions: RecipeInstructions?

    /// The server's checklist when it sent one; the app's own reading of the steps otherwise.
    /// What's skipped for this meal isn't used, so it isn't listed (build 123).
    var ingredients: [CookIngredient] {
        if let checklist = instructions?.checklist {
            return CookChecklist.used(checklist.cookIngredients(recipe: recipe))
        }
        return CookChecklist.used(
            CookChecklist.make(recipe: recipe, servings: servings ?? 0, instructions: instructions))
    }

    var stepGroups: [CookStepGroup] {
        if let checklist = instructions?.checklist { return CookChecklist.used(checklist.cookStepGroups) }
        return CookChecklist.used(
            CookChecklist.byStep(recipe: recipe, servings: servings ?? 0, instructions: instructions))
    }

    /// What to keep for later meals, without anything this meal skips: a saved answer from an
    /// older server may still name it.
    var saveForLater: [InstructionSaveForLater] {
        guard let instructions else { return [] }
        return CookChecklist.used(instructions.saveForLater, ingredients: instructions.ingredients)
    }
}

extension CookStepsView {
    var title: LocalizedStringKey {
        switch self {
        case .steps: "Step by Step"
        case .card: "Recipe Card"
        }
    }
}

enum CookTab: String, CaseIterable, Identifiable {
    case ingredients, steps, notes
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .ingredients: "Ingredients"
        case .steps: "Steps"
        case .notes: "Notes"
        }
    }
}

// MARK: - Header

/// The dish's name at the top of the cooking screen: wraps to two lines rather than being cut,
/// at spaces only ("One-Pan Beef" / "Stir-Fry Tacos", not "Stir-" / "Fry").
struct CookTitle: View {
    let name: String

    var body: some View {
        Text(RecipeFormat.unbrokenTitle(name))
            .font(DS.Typography.title)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Text(name))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(CookHeaderIDs.title)
    }
}

/// For the UI tests: the dish's name and its Serves and time line, which show on every recipe's
/// cooking screen (Hark's build 123 review, round 11).
enum CookHeaderIDs {
    static let title = "cook.title"
    static let facts = "cook.servesAndTime"
}

struct CookHeader: View {
    let dish: CookDish
    /// The iPad's ingredient column names the dish here; a phone names it above the tabs.
    var showsName = true
    @Environment(\.cookPalette) private var palette

    @ScaledMetric(relativeTo: .body) private var photoSize: CGFloat = 88

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            if showsName {
                CookTitle(name: dish.recipe.name)
            }
            HStack(alignment: .center, spacing: DS.Space.ml) {
                // Only a recipe with a photo keeps room for one: with none, the Serves line moves
                // up under the name instead of sitting beside a blank square (Merrill, Nov 23).
                if let url = dish.recipe.imageURL {
                    RecipePhoto(
                        url: url, aspectRatio: 1, pointWidth: photoSize, cornerRadius: DS.Radius.large,
                        title: dish.recipe.name
                    )
                    .frame(width: photoSize, height: photoSize)
                    .qaMarker(QAMarkers.cookPhoto, label: dish.recipe.name, isShown: true)
                }
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    if let servings = dish.servings {
                        Text(MenuFormat.servings(servings))
                            .font(DS.Typography.headline)
                    }
                    if let minutes = dish.recipe.displayMinutes {
                        Text(RecipeFormat.minutes(minutes))
                            .font(DS.Typography.subheadline)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(CookHeaderIDs.facts)
            }
            .dsFadesAtBarEdge()
        }
    }
}

// MARK: - Ingredients

/// The checklist. An ingredient split across steps opens into its shares, each ticked as it
/// goes in.
///
/// Every row has the same columns, in both layouts: the check, the amount right-aligned in a
/// fixed column in one quiet style, then the name. Headings and rows share one leading edge.
struct CookIngredientList: View {
    @Environment(\.cookPalette) private var palette
    let dish: CookDish
    let session: CookSession
    var layout: CookIngredientLayout = .all
    /// On the recipe card: only this step's rows from the by-step list (0 for Have Ready), set
    /// closer together, with no title or heading, since the step's box already says its number.
    var cardStep: Int? = nil
    /// In a recipe card step's box: its rows in two columns, compact, with the amount before the
    /// name and any prep or Save Some for Later as a small line under it (build 143).
    var compact = false
    /// The step's text already says every amount, so the compact rows show names only.
    var namesOnly = false
    /// In a recipe card step's box whose text needs the room: one line of names to tick, which
    /// scrolls sideways when there are more than fit (build 144).
    var chips = false
    /// On the recipe card's Have Ready: every ingredient of the recipe, in the recipe's order, with
    /// its prep where a step gives it one ("butter, softened"). The by-step list keeps each
    /// ingredient once, under its step; this is the one place to see everything to gather.
    var gather = false

    /// The amount column, left-aligned and wide enough for "1 ½ Tbsp"; it grows with the text.
    @ScaledMetric(relativeTo: .subheadline) private var amountWidth: CGFloat = 64

    /// The space between an amount's words when it wraps in its column.
    @ScaledMetric(relativeTo: .subheadline) private var amountSpace: CGFloat = 4

    /// Where a row's name starts: after the check and the amount column.
    private var nameInset: CGFloat { CookCircle.size + DS.Space.m + amountWidth + DS.Space.m }
    /// Where a row's shares start: under the amount column, so their text has room.
    private var partInset: CGFloat { CookCircle.size / 2 }

    var body: some View {
        if gather {
            gatherRows
        } else if let cardStep, chips {
            chipRow(step: cardStep)
        } else if let cardStep, compact {
            compactRows(step: cardStep)
        } else if let cardStep {
            cardRows(step: cardStep)
        } else {
            list
        }
    }

    /// Every ingredient, once. Where Have Ready already holds the ingredient with a prep note, that
    /// row is used so the note shows; the rest are the recipe's own rows.
    @ViewBuilder
    private var gatherRows: some View {
        let groups = CookStepGroups.shown(dish.stepGroups)
        let reminders = CookStepGroups.saveReminderRows(groups, notes: dish.saveForLater)
        let ready = groups.first(where: { $0.index == 0 })?.items ?? []
        VStack(alignment: .leading, spacing: 0) {
            ForEach(dish.ingredients) { ingredient in
                let key = ingredient.ingredientKey ?? ingredient.name.lowercased()
                if let item = ready.first(where: { ($0.ingredientKey ?? $0.name.lowercased()) == key }) {
                    stepItemRow(item, showsSave: reminders.contains(item.id))
                    ForEach(Array(item.parts.enumerated()), id: \.offset) { index, part in
                        stepPartRow(part, index: index, of: item, isLast: index == item.parts.count - 1)
                    }
                } else {
                    ingredientRow(ingredient)
                    ForEach(ingredient.parts) { part in
                        partRow(
                            part, of: ingredient,
                            isLast: part.id == ingredient.parts.last?.id && ingredient.components.isEmpty)
                    }
                    ForEach(Array(ingredient.components.enumerated()), id: \.offset) { index, component in
                        componentRow(
                            component, id: ingredient.componentID(index),
                            isLast: index == ingredient.components.count - 1)
                    }
                }
                Divider().padding(.leading, nameInset)
            }
        }
    }

    /// One step's rows on the recipe card: the same rows as the by-step list, with their shares,
    /// what's left over, and what to save for later.
    @ViewBuilder
    private func cardRows(step: Int) -> some View {
        let groups = CookStepGroups.shown(dish.stepGroups)
        let reminders = CookStepGroups.saveReminderRows(groups, notes: dish.saveForLater)
        if let group = groups.first(where: { $0.index == step }) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(group.items) { item in
                    stepItemRow(item, showsSave: reminders.contains(item.id))
                    ForEach(Array(item.parts.enumerated()), id: \.offset) { index, part in
                        stepPartRow(part, index: index, of: item, isLast: index == item.parts.count - 1)
                    }
                    if item.id != group.items.last?.id {
                        Divider().padding(.leading, nameInset)
                    }
                }
            }
        }
    }

    /// One step's rows in a recipe card's box: two columns, read across, each row the check, the
    /// amount and name on one line, and a small line under it for prep or what to save.
    @ViewBuilder
    private func compactRows(step: Int) -> some View {
        let groups = CookStepGroups.shown(dish.stepGroups)
        let reminders = CookStepGroups.saveReminderRows(groups, notes: dish.saveForLater)
        if let group = groups.first(where: { $0.index == step }) {
            let pairs = stride(from: 0, to: group.items.count, by: 2).map {
                Array(group.items[$0..<min($0 + 2, group.items.count)])
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .top, spacing: DS.Space.m) {
                        ForEach(pair) { item in
                            compactItem(item, showsSave: reminders.contains(item.id))
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        if pair.count == 1 {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
        }
    }

    /// One step's ingredients on one line in a recipe card's box: each a small check and its
    /// name, read across, scrolling sideways when they don't all fit.
    @ViewBuilder
    private func chipRow(step: Int) -> some View {
        let groups = CookStepGroups.shown(dish.stepGroups)
        if let group = groups.first(where: { $0.index == step }) {
            ScrollView(.horizontal) {
                HStack(spacing: DS.Space.xs) {
                    ForEach(group.items) { item in
                        chip(item)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    private func chip(_ item: CookStepItem) -> some View {
        let isChecked = session.isChecked(item.id, recipe: dish.recipe.id)
        let quiet = isChecked || item.isLeftOut
        let split = RecipeFormat.splitOrAmount(item.amountText)
        let name = RecipeFormat.displayName(RecipeFormat.countedName(item.name, amount: split.amount))
        return Button {
            session.toggle(item, recipe: dish.recipe.id)
        } label: {
            HStack(spacing: DS.Space.xxs) {
                CookCircle(isChecked: isChecked, small: true)
                    .scaleEffect(0.8)
                    .frame(width: CookCircle.smallSize * 0.8, height: CookCircle.smallSize * 0.8)
                Text(name)
                    .font(DS.Typography.caption.weight(.semibold))
                    .strikethrough(quiet)
                    .foregroundStyle(quiet ? palette.secondaryText : palette.text)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.vertical, DS.Space.xxs)
            .padding(.horizontal, DS.Space.xs)
            .background(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(item.isLeftOut)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(QAMarkers.cookIngredient)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }

    private func compactItem(_ item: CookStepItem, showsSave: Bool) -> some View {
        let isChecked = session.isChecked(item.id, recipe: dish.recipe.id)
        let quiet = isChecked || item.isLeftOut
        let save = showsSave ? dish.instructions?.saveForLater(ingredientKey: item.ingredientKey) : nil
        let split = RecipeFormat.splitOrAmount(item.amountText)
        let note = RecipeFormat.cookNote(or: split.or, prep: item.prep)
        let amount = namesOnly ? nil : split.amount.flatMap { $0.isEmpty ? nil : $0 }
        let name = RecipeFormat.countedName(item.name, amount: split.amount)
        var line = Text(verbatim: "")
        if let amount {
            line =
                line
                + Text(verbatim: RecipeFormat.unbrokenAmount(amount) + "\u{00A0}")
                .foregroundStyle(palette.secondaryText)
        }
        line = line + Text(RecipeFormat.displayName(name)).fontWeight(.semibold)
        return VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Button {
                session.toggle(item, recipe: dish.recipe.id)
            } label: {
                HStack(alignment: .top, spacing: DS.Space.xs) {
                    CookCircle(isChecked: isChecked, small: true)
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xxs) {
                            line
                                .font(DS.Typography.subheadline)
                                .strikethrough(quiet)
                                .foregroundStyle(quiet ? palette.secondaryText : palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                            CookFlagBadge(ingredientKey: item.ingredientKey)
                        }
                        if let note {
                            Text(verbatim: RecipeFormat.unbroken(note))
                                .font(DS.Typography.caption)
                                .italic()
                                .foregroundStyle(palette.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let save, !item.isLeftOut {
                            CookSaveBadge(text: save.short)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item.isLeftOut)
            .modifier(CookFlagMenu(ingredientKey: item.ingredientKey, name: item.name))
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier(QAMarkers.cookIngredient)
            .accessibilityLabel(
                Text(
                    [amount, name, note, item.isLeftOut ? nil : save?.short].compactMap { $0 }
                        .joined(separator: " "))
            )
            .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
            ForEach(Array(item.parts.enumerated()), id: \.offset) { index, part in
                compactPart(part, index: index, of: item)
            }
        }
    }

    /// A share of an ingredient in a recipe card's box, small, under its row.
    private func compactPart(_ part: String, index: Int, of item: CookStepItem) -> some View {
        let isChecked = session.isChecked(item.partID(index), recipe: dish.recipe.id)
        return Button {
            session.togglePart(index, of: item, recipe: dish.recipe.id)
        } label: {
            HStack(alignment: .top, spacing: DS.Space.xs) {
                CookCircle(isChecked: isChecked, small: true)
                    .scaleEffect(0.8)
                Text(part)
                    .font(DS.Typography.caption)
                    .strikethrough(isChecked)
                    .foregroundStyle(isChecked ? palette.secondaryText : palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.leading, CookCircle.smallSize + DS.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ingredients")
                .font(DS.Typography.sectionTitle)
                .foregroundStyle(palette.accent)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, DS.Space.s)
                .dsFadesAtBarEdge(heading: true)
            if !dish.saveForLater.isEmpty {
                CookSaveForLaterCard(notes: dish.saveForLater)
                    .padding(.bottom, DS.Space.s)
                    .dsFadesAtBarEdge()
            }
            switch layout {
            case .all:
                ForEach(dish.ingredients) { ingredient in
                    ingredientRow(ingredient)
                        .dsFadesAtBarEdge()
                    ForEach(ingredient.parts) { part in
                        partRow(
                            part, of: ingredient,
                            isLast: part.id == ingredient.parts.last?.id && ingredient.components.isEmpty
                        )
                        .dsFadesAtBarEdge()
                    }
                    ForEach(Array(ingredient.components.enumerated()), id: \.offset) { index, component in
                        componentRow(
                            component, id: ingredient.componentID(index),
                            isLast: index == ingredient.components.count - 1
                        )
                        .dsFadesAtBarEdge()
                    }
                    Divider().padding(.leading, nameInset)
                        .dsFadesAtBarEdge()
                }
            case .byStep:
                let current = session.current(recipe: dish.recipe.id)
                let groups = CookStepGroups.shown(dish.stepGroups)
                let reminders = CookStepGroups.saveReminderRows(
                    groups, notes: dish.saveForLater)
                ForEach(groups) { group in
                    stepGroup(group, isCurrent: group.index == current, reminders: reminders)
                }
            }
        }
    }

    /// One step's ingredients under a bold heading with a green underline; the step you're on
    /// gets a tinted background that reaches past the rows, so the text keeps its edge.
    private func stepGroup(_ group: CookStepGroup, isCurrent: Bool, reminders: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(CookStepGroupTitle.text(group.index))
                .font(DS.Typography.sectionTitle)
                .padding(.bottom, DS.Space.xxs)
                .overlay(alignment: .bottom) {
                    Capsule().fill(DS.Colors.accent).frame(height: 3).offset(y: 2)
                }
                .padding(.top, DS.Space.l)
                .padding(.bottom, DS.Space.xs)
                .accessibilityAddTraits(.isHeader)
                .dsFadesAtBarEdge(heading: true)
            ForEach(group.items) { item in
                stepItemRow(item, showsSave: reminders.contains(item.id))
                    .dsFadesAtBarEdge()
                ForEach(Array(item.parts.enumerated()), id: \.offset) { index, part in
                    stepPartRow(part, index: index, of: item, isLast: index == item.parts.count - 1)
                        .dsFadesAtBarEdge()
                }
                Divider().padding(.leading, nameInset)
                    .dsFadesAtBarEdge()
            }
        }
        .padding(.bottom, DS.Space.xxs)
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .fill(isCurrent ? DS.Colors.accentFill : Color.clear)
                .padding(.horizontal, -DS.Space.s)
        }
    }

    /// The check, the amount in its column, and the name with what's under it.
    private func row(
        isChecked: Bool, isQuiet: Bool, amount: String?, name: String, ingredientKey: String?,
        @ViewBuilder details: () -> some View
    ) -> some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            CookCircle(isChecked: isChecked)
            // A long amount wraps inside its column (Hark's build 136 review, item 1), but never
            // between a number and its unit ("¼ / cup" on an iPad in portrait, build 122 round 5).
            CookAmountColumn(width: amountWidth, spacing: amountSpace) {
                ForEach(Array(RecipeFormat.amountWords(amount ?? "").enumerated()), id: \.offset) { _, word in
                    Text(verbatim: word)
                        .font(DS.Typography.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                        .strikethrough(isQuiet)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                HStack(spacing: DS.Space.xs) {
                    Text(RecipeFormat.displayName(name))
                        .font(DS.Typography.body.weight(.semibold))
                        // Wraps in a narrow column instead of being cut short.
                        .fixedSize(horizontal: false, vertical: true)
                        .strikethrough(isQuiet)
                        .foregroundStyle(isQuiet ? palette.secondaryText : palette.text)
                    CookFlagBadge(ingredientKey: ingredientKey)
                }
                details()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, cardStep == nil ? DS.Space.s : DS.Space.xs)
        .contentShape(Rectangle())
    }

    private func stepItemRow(_ item: CookStepItem, showsSave: Bool) -> some View {
        let isChecked = session.isChecked(item.id, recipe: dish.recipe.id)
        let quiet = isChecked || item.isLeftOut
        let save = showsSave ? dish.instructions?.saveForLater(ingredientKey: item.ingredientKey) : nil
        // "1 tsp" in the amount column, "or 1 bouillon cube" under the name.
        let split = RecipeFormat.splitOrAmount(item.amountText)
        let note = RecipeFormat.cookNote(or: split.or, prep: item.prep)
        return Button {
            session.toggle(item, recipe: dish.recipe.id)
        } label: {
            row(
                isChecked: isChecked, isQuiet: quiet, amount: split.amount,
                name: RecipeFormat.countedName(item.name, amount: split.amount),
                ingredientKey: item.ingredientKey
            ) {
                if let prep = note {
                    Text(verbatim: RecipeFormat.unbroken(prep))
                        .font(DS.Typography.subheadline)
                        .italic()
                        .foregroundStyle(palette.secondaryText)
                }
                if let save, !item.isLeftOut {
                    CookSaveBadge(text: save.short)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(item.isLeftOut)
        .modifier(CookFlagMenu(ingredientKey: item.ingredientKey, name: item.name))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(QAMarkers.cookIngredient)
        .accessibilityLabel(
            Text(
                [
                    split.amount, RecipeFormat.countedName(item.name, amount: split.amount), note,
                    item.isLeftOut ? nil : save?.short,
                ].compactMap { $0 }
                    .joined(separator: " "))
        )
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }

    /// A share of an ingredient ("1 Tbsp for step 1, melted"), on a branch under its row.
    private func shareRow(isChecked: Bool, isLast: Bool, text: Text) -> some View {
        HStack(spacing: DS.Space.sm) {
            CookBranch(isLast: isLast)
                .frame(width: DS.Space.l)
            CookCircle(isChecked: isChecked, small: true)
            text
                .font(DS.Typography.subheadline)
                .strikethrough(isChecked)
                .foregroundStyle(isChecked ? palette.secondaryText : palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.leading, partInset)
        .frame(minHeight: DS.Size.tapTarget)
        .contentShape(Rectangle())
    }

    private func stepPartRow(_ part: String, index: Int, of item: CookStepItem, isLast: Bool) -> some View {
        let isChecked = session.isChecked(item.partID(index), recipe: dish.recipe.id)
        return Button {
            session.togglePart(index, of: item, recipe: dish.recipe.id)
        } label: {
            shareRow(isChecked: isChecked, isLast: isLast, text: Text(part))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }

    private func ingredientRow(_ ingredient: CookIngredient) -> some View {
        let isChecked = session.isChecked(ingredient.id, recipe: dish.recipe.id)
        let save = dish.instructions?.saveForLater(ingredientKey: ingredient.ingredientKey)
        let split = RecipeFormat.splitOrAmount(ingredient.amountText)
        return Button {
            session.toggle(ingredient, recipe: dish.recipe.id)
        } label: {
            row(
                isChecked: isChecked, isQuiet: isChecked || ingredient.isLeftOut, amount: split.amount,
                name: ingredient.shownName ?? ingredient.name, ingredientKey: ingredient.ingredientKey
            ) {
                if let other = split.or {
                    Text(verbatim: other)
                        .font(DS.Typography.subheadline)
                        .italic()
                        .foregroundStyle(palette.secondaryText)
                }
                if ingredient.isLeftOut {
                    Text("You skip this")
                        .font(DS.Typography.caption)
                        .foregroundStyle(palette.secondaryText)
                } else if let save {
                    CookSaveBadge(text: save.short)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(ingredient.isLeftOut)
        .modifier(CookFlagMenu(ingredientKey: ingredient.ingredientKey, name: ingredient.name))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(QAMarkers.cookIngredient)
        .accessibilityLabel(
            Text(
                [split.amount, ingredient.shownName ?? ingredient.name, split.or].compactMap { $0 }.joined(
                    separator: " "))
        )
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }

    private func partRow(_ part: CookPart, of ingredient: CookIngredient, isLast: Bool) -> some View {
        let isChecked = session.isChecked(part.id, recipe: dish.recipe.id)
        return Button {
            session.toggle(part, of: ingredient, recipe: dish.recipe.id)
        } label: {
            shareRow(isChecked: isChecked, isLast: isLast, text: Text("\(part.amountText) for step \(part.stepIndex)"))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(part.amountText) of \(ingredient.name) for step \(part.stepIndex)"))
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }

    /// One thing a home-made sauce or blend is mixed from: "1 tsp Chili Powder".
    private func componentRow(_ component: String, id: String, isLast: Bool) -> some View {
        let isChecked = session.isChecked(id, recipe: dish.recipe.id)
        return Button {
            session.toggle(id: id, recipe: dish.recipe.id)
        } label: {
            shareRow(isChecked: isChecked, isLast: isLast, text: Text(component))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : .isButton)
    }
}

/// The by-step list's groups as shown.
enum CookStepGroups {
    /// Each ingredient is listed once (build 122, Hark's review item 16): Have Ready keeps only
    /// what no step names, plus the rows that are a job of their own before cooking starts (a
    /// blend to mix first, butter to cut up or soften for a later step). Everything a step uses
    /// is listed under that step, and Have Ready goes away when nothing is left in it.
    ///
    /// A lime or lemon a step cuts whole is listed once too, in that step, whose row already says
    /// where it goes and what's left ("1 Lime halved, ½ for step 3, ½ left over"): Have Ready's
    /// "1 Lime for steps 1 and 3, ½ left over" listed it a second time (Hark's build 123 review,
    /// round 12). The step is where it's cut, so it's checked off there.
    nonisolated static func shown(_ groups: [CookStepGroup]) -> [CookStepGroup] {
        guard let readyIndex = groups.firstIndex(where: { $0.index == 0 }) else { return groups }
        let key = { (item: CookStepItem) in item.ingredientKey ?? item.name.lowercased() }
        let stepItems = groups.filter { $0.index > 0 }.flatMap(\.items)
        let stepKeys = Set(stepItems.map(key))
        let sayLeftOver = Set(stepItems.filter { leftOver($0.prep) != nil }.map(key))
        let ready = groups[readyIndex].items.filter { item in
            if item.parts.isEmpty, let left = leftOver(item.prep), sayLeftOver.contains(key(item)),
                stepItems.contains(where: { key($0) == key(item) && leftOver($0.prep) == left })
            {
                return false
            }
            return item.prep != nil || !item.parts.isEmpty || !stepKeys.contains(key(item))
        }
        var out = groups
        if ready.isEmpty {
            out.remove(at: readyIndex)
        } else {
            out[readyIndex] = CookStepGroup(index: 0, items: ready)
        }
        return out
    }

    /// What a row says is left over: "½" from "halved, ½ for step 3, ½ left over".
    private nonisolated static func leftOver(_ prep: String?) -> String? {
        guard let prep, prep.hasSuffix(" left over") else { return nil }
        let rest = prep.dropLast(" left over".count)
        return String(rest.split(separator: ",").last ?? rest[...]).trimmingCharacters(in: .whitespaces)
    }

    /// The rows that carry a "Save ½ Lemon for Pesto" reminder: only the first row of each
    /// ingredient with a note, so the reminder shows once, where the ingredient first goes in,
    /// and not again on every step that uses it (build 122, Hark's review item 4).
    nonisolated static func saveReminderRows(
        _ groups: [CookStepGroup], notes: [InstructionSaveForLater]
    ) -> Set<String> {
        let keys = Set(notes.compactMap(\.ingredientKey).filter { !$0.isEmpty })
        var seen = Set<String>()
        var rows = Set<String>()
        for item in groups.flatMap(\.items) where !item.isLeftOut {
            guard let key = item.ingredientKey, keys.contains(key), seen.insert(key).inserted else { continue }
            rows.insert(item.id)
        }
        return rows
    }
}

/// A by-step group's heading: "Have Ready" for what to gather first, then "Step 1", "Step 2".
enum CookStepGroupTitle {
    static func text(_ index: Int) -> String {
        index == 0 ? String(localized: "Have Ready") : String(localized: "Step \(index)")
    }
}

/// What to keep for the week's later meals, at the top of the checklist: the mushrooms bought
/// for two dinners shouldn't all go into the first.
struct CookSaveForLaterCard: View {
    @Environment(\.cookPalette) private var palette
    let notes: [InstructionSaveForLater]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Label("Save Some for Later", systemImage: "refrigerator")
                .font(.headline)
                .foregroundStyle(palette.leftovers)
                .accessibilityAddTraits(.isHeader)
            ForEach(notes) { note in
                (Text(RecipeFormat.displayName(note.name)).fontWeight(.semibold) + Text(": ") + Text(note.text))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.medium).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.medium).strokeBorder(Color.orange.opacity(0.35)))
        .accessibilityElement(children: .combine)
    }
}

/// "Save 4 oz for Beef Stir Fry" under a checklist row.
private struct CookSaveBadge: View {
    @Environment(\.cookPalette) private var palette
    let text: String

    var body: some View {
        Label(text, systemImage: "refrigerator")
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.leftovers)
            .labelStyle(.titleAndIcon)
    }
}

/// The tree line from an ingredient to its parts: down the side, then across to the part. The
/// last part's line stops at its row.
private struct CookBranch: View {
    @Environment(\.cookPalette) private var palette
    let isLast: Bool

    var body: some View {
        GeometryReader { geometry in
            Path { path in
                let x: CGFloat = 4, mid = geometry.size.height / 2
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: isLast ? mid : geometry.size.height))
                path.move(to: CGPoint(x: x, y: mid))
                path.addLine(to: CGPoint(x: geometry.size.width, y: mid))
            }
            .stroke(palette.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}

/// Press and hold an ingredient: "Pick a different product next time", for the saved product
/// that didn't work out. Shown only when there is a saved product to flag.
private struct CookFlagMenu: ViewModifier {
    let ingredientKey: String?
    let name: String

    @Environment(ShoppingStore.self) private var shopping
    @State private var failed = false

    func body(content: Content) -> some View {
        if let key = ingredientKey, shopping.hasSavedProduct(ingredientKey: key) {
            let flagged = shopping.isChangeRequested(ingredientKey: key)
            content
                .contextMenu {
                    Button(
                        flagged ? "Keep This Product" : "Pick a Different Product Next Time",
                        systemImage: flagged ? "flag.slash" : "flag"
                    ) {
                        Task {
                            do {
                                try await shopping.setChangeRequest(ingredientKey: key, flagged: !flagged)
                            } catch {
                                failed = true
                            }
                        }
                    }
                }
                .alert("Couldn’t Save That", isPresented: $failed) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Check your connection and try again.")
                }
        } else {
            content
        }
    }
}

/// A small flag beside an ingredient whose product was flagged.
private struct CookFlagBadge: View {
    @Environment(\.cookPalette) private var palette
    let ingredientKey: String?
    @Environment(ShoppingStore.self) private var shopping

    var body: some View {
        if let key = ingredientKey, shopping.isChangeRequested(ingredientKey: key) {
            Image(systemName: "flag.fill")
                .font(.caption)
                .foregroundStyle(palette.leftovers)
                .accessibilityLabel("Flagged to change next time")
        }
    }
}

/// A rounded square check, filled with the accent when done: one style for every row.
private struct CookCircle: View {
    @Environment(\.cookPalette) private var palette
    static let size: CGFloat = 26
    static let smallSize: CGFloat = 20

    let isChecked: Bool
    var small = false

    var body: some View {
        let size = small ? Self.smallSize : Self.size
        let shape = RoundedRectangle(cornerRadius: DS.Radius.small * size / Self.size, style: .continuous)
        ZStack {
            shape.strokeBorder(isChecked ? palette.accent : palette.secondaryText, lineWidth: 1.5)
            if isChecked {
                shape.fill(palette.accent)
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.45, weight: .bold))
                    .foregroundStyle(DS.Colors.onAccent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Steps

/// The steps, with their photos. Tapping a step marks it as the one you're on; the others fade
/// back so it's easy to find again after looking away.
struct CookStepList: View {
    let dish: CookDish
    let session: CookSession
    @Binding var timerRequest: CookTimerRequest?
    var timerLabel: (Int) -> String = { String(localized: "Step \($0)") }
    var startTimer: (CookTimerRequest, Int) -> Void = { _, _ in }

    var body: some View {
        let current = session.current(recipe: dish.recipe.id)
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text("Steps")
                .font(DS.Typography.sectionTitle)
                .foregroundStyle(DS.Colors.accent)
                .accessibilityAddTraits(.isHeader)
                .dsFadesAtBarEdge()
            if let steps = dish.instructions?.steps, !steps.isEmpty {
                ForEach(steps) { step in
                    stepCard(index: step.index, imageURL: step.imageURL, current: current) {
                        VStack(alignment: .leading, spacing: DS.Space.sm) {
                            InstructionStepText(step: step, showsTimers: true)
                                .font(.title3)
                            // How to make a specialty, or what to use instead.
                            ForEach(step.notes) { note in
                                InstructionNoteLabel(note: note)
                            }
                        }
                    }
                }
            } else {
                ForEach(dish.recipe.steps) { step in
                    stepCard(index: step.index, imageURL: step.imageURL, current: current) {
                        CookTimerText.text(step.text, step: step.index)
                            .font(.title3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let instructions = dish.instructions {
                SafeTemperaturesFooter(instructions: instructions)
            }
        }
    }

    private func stepCard(
        index: Int, imageURL: URL?, current: Int?, @ViewBuilder text: () -> some View
    ) -> some View {
        let isCurrent = current == index
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            Text("Step \(index)")
                .font(DS.Typography.headline)
                .foregroundStyle(isCurrent ? DS.Colors.accent : DS.Colors.secondaryText)
            text()
            if let imageURL {
                RecipePhoto(url: imageURL, aspectRatio: 16.0 / 9.0, pointWidth: 520, cornerRadius: DS.Radius.medium)
                    .frame(maxWidth: 520)
            }
        }
        // The highlight reaches past the text, so every step keeps the headings' leading edge.
        .padding(.vertical, DS.Space.ml)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .fill(isCurrent ? DS.Colors.accentFill : Color.clear)
                .padding(.horizontal, -DS.Space.ml)
        }
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.large)
                .strokeBorder(isCurrent ? DS.Colors.accent : Color.clear, lineWidth: 2)
                .padding(.horizontal, -DS.Space.ml)
        }
        .opacity(current == nil || isCurrent ? 1 : 0.45)
        // A short step fades out whole under the bar; a tall one keeps the bar's gradient.
        .dsFadesAtBarEdge()
        .modifier(
            CookStepTap(
                index: index, dish: dish, session: session, isCurrent: isCurrent, timerRequest: $timerRequest,
                timerLabel: timerLabel, startTimer: startTimer))
    }
}

/// What every step on the cooking screen does, in the list and on the recipe card: a tap marks it
/// as the step you're on (again to clear), VoiceOver reads it as one button, and a time tapped in
/// its text opens the timer setup beside it.
struct CookStepTap: ViewModifier {
    let index: Int
    let dish: CookDish
    let session: CookSession
    let isCurrent: Bool
    @Binding var timerRequest: CookTimerRequest?
    let timerLabel: (Int) -> String
    let startTimer: (CookTimerRequest, Int) -> Void
    /// Off for the parts of a step split around its ingredients on the recipe card: the step's
    /// whole box opens the timer setup instead (`marksStep` off).
    var opensTimers = true
    /// Off on a step's whole box when its parts take the taps themselves, so the box only opens
    /// the timer setup.
    var marksStep = true

    // No popover at all where it can't open: a part's popover inside the box's kept the box's
    // from opening (the recipe card's timer setup, build 140).
    @ViewBuilder
    func body(content: Content) -> some View {
        switch (marksStep, opensTimers) {
        case (true, true): timerSetup(marking(content))
        case (true, false): marking(content)
        case (false, _): timerSetup(content)
        }
    }

    private func marking(_ content: Content) -> some View {
        content
            .contentShape(Rectangle())
            // Simultaneous, so a time in the text still opens its timer (and marks this step).
            .simultaneousGesture(
                TapGesture().onEnded {
                    withAnimation(.easeOut(duration: 0.2)) { session.tapStep(index, recipe: dish.recipe.id) }
                }
            )
            // A part of a split step keeps its own pieces, so a time in its text stays a link of
            // its own to tap: combined inside the split box, the card's times had none.
            .accessibilityElement(children: opensTimers ? .combine : .contain)
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(Text(isCurrent ? "Tap to clear" : "Marks this as the step you’re on"))
    }

    private func timerSetup(_ content: some View) -> some View {
        content
            .popover(
                item: Binding(
                    get: { timerRequest?.step == index ? timerRequest : nil },
                    set: { if $0 == nil, timerRequest?.step == index { timerRequest = nil } })
            ) { request in
                CookTimerSetup(request: request, label: request.subject ?? timerLabel(index)) { seconds in
                    startTimer(request, seconds)
                }
                // A popover on a phone can open off the top of the screen; a short sheet always fits.
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.height(320)])
            }
    }
}

// MARK: - Notes

/// The cook's own notes on the recipe, saved as they type. Nobody else sees them.
struct CookNotesEditor: View {
    let recipeID: String
    /// Told the text as it's typed, for a copy shown elsewhere (the recipe card's).
    var onText: (String) -> Void = { _ in }

    @Environment(RecipeLibrary.self) private var library
    @State private var text = ""
    @State private var saved = ""
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text("My Notes")
                .font(DS.Typography.sectionTitle)
                .foregroundStyle(DS.Colors.accent)
                .accessibilityAddTraits(.isHeader)
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("What you changed, or what to try next time")
                        .foregroundStyle(DS.Colors.quietText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, DS.Space.s)
                        .accessibilityHidden(true)
                }
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 120)
                    .disabled(!loaded)
                    .accessibilityLabel("My notes")
            }
            .padding(DS.Space.s)
            .background(DS.Colors.subtleFill, in: RoundedRectangle(cornerRadius: DS.Radius.medium))
            Text(failed ? "Couldn’t save your note. It’ll try again as you type." : "Only you see this.")
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
        }
        .task(id: recipeID) {
            loaded = false
            let note = try? await library.note(recipeID: recipeID)
            text = note?.text ?? ""
            saved = text
            loaded = true
        }
        .onChange(of: text) { _, new in
            if loaded { onText(new) }
        }
        // Saved as it closes too, so the last words typed aren't lost to the pause before a save.
        .onDisappear {
            guard loaded, text != saved else { return }
            let recipeID = recipeID, text = text, library = library
            Task { _ = try? await library.saveNote(recipeID: recipeID, text: text) }
        }
        .task(id: text) {
            guard loaded, text != saved else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                let note = try await library.saveNote(recipeID: recipeID, text: text)
                saved = note.text == text.trimmingCharacters(in: .whitespacesAndNewlines) ? text : saved
                failed = false
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
        }
    }
}

// MARK: - Switcher

/// The week's dishes, for cooking two at once: the main and the garlic bread.
private struct CookSwitcher: View {
    let meals: [CookMeal]
    let selected: String
    let pick: (CookMeal) -> Void

    var body: some View {
        List {
            Section {
                ForEach(meals) { meal in
                    Button {
                        pick(meal)
                    } label: {
                        HStack(spacing: DS.Space.m) {
                            RecipePhoto(
                                url: meal.imageURL, aspectRatio: 1, pointWidth: 52, cornerRadius: DS.Radius.small
                            )
                            .frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                                Text(meal.name)
                                    .foregroundStyle(Color.primary)
                                    .lineLimit(2)
                                if let day = meal.dayText {
                                    Text(day)
                                        .font(.subheadline)
                                        .foregroundStyle(DS.Colors.secondaryText)
                                }
                            }
                            Spacer(minLength: 0)
                            if meal.recipeID == selected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityLabel("Showing")
                            }
                        }
                    }
                }
            } header: {
                DSSectionHeader { Text("This Week") }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// The amount column: its words flow onto more lines inside the column, so a long amount wraps
/// instead of pushing the name over (Hark's build 136 review, item 1). A single word wider than
/// the column ("1 ½ Tbsp" at a large text size) widens it rather than breaking.
struct CookAmountColumn: Layout {
    var width: CGFloat
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = Self.lines(subviews.map { $0.sizeThatFits(.unspecified) }, width: width, spacing: spacing)
        return CGSize(width: lines.width, height: lines.frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let lines = Self.lines(sizes, width: width, spacing: spacing)
        for (subview, frame) in zip(subviews, lines.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    /// Where each word goes, left-aligned lines filled in order, and the column's width.
    nonisolated static func lines(_ sizes: [CGSize], width: CGFloat, spacing: CGFloat)
        -> (width: CGFloat, frames: [CGRect])
    {
        let column = max(width, sizes.map(\.width).max() ?? 0)
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for size in sizes {
            if x > 0, x + spacing + size.width > column {
                y += lineHeight
                x = 0
                lineHeight = 0
            }
            let start = x > 0 ? x + spacing : 0
            frames.append(CGRect(x: start, y: y, width: size.width, height: size.height))
            x = start + size.width
            lineHeight = max(lineHeight, size.height)
        }
        return (column, frames)
    }
}
