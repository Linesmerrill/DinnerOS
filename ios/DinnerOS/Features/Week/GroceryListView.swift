import SwiftUI

/// A week's grocery list, by aisle, with local check-off and plain-text sharing. Specialty
/// ingredients add a Choose action to lines without a choice, and a "Make This Week" section
/// for house-made batches with the ingredients bought only for them.
struct GroceryListView: View {
    let week: ISOWeek

    @Environment(PlanStore.self) private var plans
    @Environment(PantryStore.self) private var pantry
    @Environment(SpecialtyStore.self) private var specialties
    @Environment(GrocerySkipStore.self) private var grocerySkips
    @Environment(HouseholdStore.self) private var households
    @Environment(UsualsStore.self) private var usuals: UsualsStore?
    /// `nil` outside the tab shell, where there is no Shop tab to switch to.
    @Environment(TabRouter.self) private var tabs: TabRouter?
    @State private var model: GroceryListModel?
    /// Set when there was no household to build the list for, so the screen says so instead of
    /// showing a spinner nothing would ever replace.
    @State private var couldNotStart = false

    /// Hiding "Add to pantry?" and specialty actions is a convenience; the API enforces `pantry.edit`.
    private var canEditPantry: Bool {
        households.access?.can(.pantryEdit) == true
    }

    /// Hiding Skip is a convenience; the API enforces `plan.edit`.
    private var canEditPlan: Bool {
        households.access?.can(.planEdit) == true
    }

    /// A change the list tried was refused for the member's role.
    private var wasForbidden: Bool {
        model?.purchaseFailure?.isForbidden == true || model?.specialtyFailure?.isForbidden == true
            || model?.skipFailure?.isForbidden == true
    }

    var body: some View {
        Group {
            if let model {
                GroceryListContent(model: model)
            } else if couldNotStart {
                ContentUnavailableView {
                    Label("Couldn’t Build the List", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Couldn’t load your household. Try again in a moment.")
                } actions: {
                    Button("Try Again") {
                        Task { await start() }
                    }
                    .buttonStyle(.dsPrimary(.small))
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Grocery List")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let tabs, households.access?.can(.shoppingEdit) == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Open in Walmart", systemImage: "cart") { tabs.openShop(week) }
                }
            }
        }
        .task { await start() }
        .onChange(of: canEditPantry) { _, canEdit in
            model?.setCanAddToPantry(canEdit)
        }
        .onChange(of: canEditPlan) { _, canEdit in
            model?.setCanSkipIngredients(canEdit)
        }
        .onChange(of: specialties.revision) {
            // The setup screen changed a choice or recorded a batch.
            Task { await model?.specialtiesDidChange() }
        }
        // Added or removed items, or ones sent after being added offline.
        .onChange(of: usuals?.revision) {
            Task { await model?.load() }
        }
        .usualsPrompt(usuals, origin: .groceryList)
        .onChange(of: grocerySkips.revision) {
            // The review sheet resumed an ingredient or changed how long a skip lasts.
            Task { await model?.skipsDidChange() }
        }
        .onChange(of: wasForbidden) { _, isForbidden in
            // The role changed elsewhere; reload it so the rest of the app matches.
            if isForbidden {
                Task { await households.load() }
            }
        }
    }

    /// Builds the list's model and loads it. `makeGroceryList` answers `nil` without a
    /// household, which used to leave the screen on a spinner forever; now it says so and
    /// offers another go.
    private func start() async {
        if model == nil {
            model = plans.makeGroceryList(
                week: week, purchases: pantry, specialties: specialties, skips: grocerySkips,
                canAddToPantry: canEditPantry, canSkipIngredients: canEditPlan)
        }
        couldNotStart = model == nil
        guard let model else { return }
        // The review sheet reads the household's skips, and this screen is the only way in.
        if let householdID = households.current?.household.id {
            await grocerySkips.activate(householdID: householdID)
        }
        // Lines confirmed as ordered on the Shop tab are checked off while this list was away.
        model.reloadChecks()
        await model.load()
        // Building the week's list asks "Add your usuals?" once.
        if let usuals, let householdID = households.current?.household.id {
            await usuals.load(week: week, householdID: householdID)
            if canEditPlan {
                usuals.ask(week: week, householdID: householdID, from: .groceryList)
            }
        }
    }
}

struct GroceryListContent: View {
    let model: GroceryListModel

    @Environment(EventReporter.self) private var events
    @Environment(PairingsStore.self) private var pairings
    @Environment(HouseholdStore.self) private var households
    @Environment(UsualsStore.self) private var usuals: UsualsStore?

    /// Hiding the action is a convenience; the API enforces `plan.edit`.
    private var canEditPlan: Bool {
        households.access?.can(.planEdit) == true && model.list?.status == .draft
    }

    @State private var removeError: String?
    @State private var isAddingItem = false

    /// Adding items is a convenience to hide; the API enforces `plan.edit`.
    private var canAddItems: Bool {
        usuals != nil && households.access?.can(.planEdit) == true && households.current != nil
    }

    /// Items added on this device while offline, not on the server's list yet.
    private var pendingItems: [NewGroceryItem] {
        guard let usuals, let householdID = households.current?.household.id else { return [] }
        return usuals.pendingItems(for: model.week, householdID: householdID)
    }

    /// Items whose contributing recipes are shown.
    @State private var expanded: Set<String> = []
    /// The line whose quick picker is open.
    @State private var picker: GrocerySpecialty?
    @State private var showsSpecialtySetup = false
    /// The "what aren't we buying?" sheet.
    @State private var showsSkipped = false
    @State private var confirmingBatch: GroceryBatch?
    @State private var exportController = GroceryExportController(remindersStore: EventKitRemindersStore())

    var body: some View {
        content
            .toolbar {
                if let text = model.plainText() {
                    ToolbarItem(placement: .topBarTrailing) {
                        // A menu, with Send to AnyList first: the system share sheet offers
                        // AnyList's Recipe Import, which reads a grocery list as a recipe.
                        Menu("Share", systemImage: "square.and.arrow.up") {
                            ForEach(GroceryListApp.all) { app in
                                Button("Send to \(app.name)", systemImage: app.systemImage) {
                                    guard let list = model.list else { return }
                                    exportController.send(list: list, checked: model.checked, to: app)
                                }
                            }
                            ShareLink(
                                item: text,
                                subject: Text("Grocery List"),
                                preview: SharePreview(
                                    Text("Grocery List: \(model.week.rangeLabel(weekStartsOn: model.weekStartsOn))"))
                            ) {
                                Label("Share List…", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
                if canAddItems {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add Item", systemImage: "plus") { isAddingItem = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        // Share already has its own button next to this menu.
                        GroceryExportActions(controller: exportController, model: model, includesShare: false)
                        if !model.checked.isEmpty {
                            Button("Uncheck All", systemImage: "circle") {
                                model.uncheckAll()
                            }
                        }
                        Button("Not Buying", systemImage: "cart.badge.minus") {
                            showsSkipped = true
                        }
                    }
                }
            }
            .groceryExportPrompts(exportController)
            .dsSheet(isPresented: $isAddingItem) {
                if let householdID = households.current?.household.id {
                    AddItemSheet(week: model.week, householdID: householdID)
                }
            }
            .dsSheet(item: $picker) { specialty in
                SpecialtyQuickPicker(specialty: specialty, model: model)
            }
            .alert("Couldn’t Remove That", isPresented: Binding(presenting: $removeError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(removeError ?? "")
            }
            .dsSheet(isPresented: $showsSpecialtySetup) {
                SpecialtyIngredientsSheet()
            }
            .dsSheet(isPresented: $showsSkipped) {
                SkippedIngredientsSheet(week: model.week)
            }
            .alert(
                model.skipFailure?.title ?? "",
                isPresented: Binding(
                    get: { model.skipFailure != nil },
                    set: { isPresented in
                        if !isPresented { model.dismissSkipFailure() }
                    }),
                presenting: model.skipFailure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
            .confirmationDialog(
                confirmingBatch.map { String(localized: "Made \($0.specialtyName)?") } ?? "",
                isPresented: Binding(presenting: $confirmingBatch),
                titleVisibility: .visible,
                presenting: confirmingBatch
            ) { batch in
                Button("Made It") {
                    Task { await model.recordBatch(batch) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { batch in
                Text(
                    "Adds \(SpecialtyFormat.batchCount(max(batch.batches, 1), yield: batch.batchYield)) of \(batch.specialtyName) to the pantry."
                )
            }
            .alert(
                model.specialtyFailure?.title ?? "",
                isPresented: Binding(
                    get: { model.specialtyFailure != nil },
                    set: { isPresented in
                        if !isPresented { model.dismissSpecialtyFailure() }
                    }),
                presenting: model.specialtyFailure
            ) { failure in
                if !failure.isForbidden {
                    Button("Try Again") {
                        Task { await model.retrySpecialtyAction(failure) }
                    }
                }
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            ProgressView("Building the list…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Build the List", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await model.load() }
                }
                .buttonStyle(.dsPrimary(.small))
            }
        case .loaded:
            if let list = model.list {
                listView(list)
            }
        }
    }

    private func listView(_ list: GroceryList) -> some View {
        let layout = GroceryListLayout(list)
        return List {
            if let refreshError = model.refreshError {
                FormErrorLabel(message: refreshError)
            }
            Section {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(model.week.rangeLabel(weekStartsOn: model.weekStartsOn))
                        .font(.headline)
                    if !list.isEmpty {
                        Text("\(model.remainingCount) of \(list.allItems.count) left to check off")
                            .font(.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                }
                if !list.skipped.isEmpty {
                    SkippedEntriesNotice(skipped: list.skipped)
                }
            } footer: {
                DSSectionFooter {
                    if !list.isEmpty {
                        Text("Checks are saved on this device only.")
                    }
                }
            }
            if list.isEmpty {
                ContentUnavailableView(
                    "Nothing to Buy", systemImage: "cart",
                    description: Text("Add recipes to this week to build its grocery list.")
                )
                .listRowBackground(Color.clear)
            }
            if model.canChangeSpecialties && !layout.needsChoice.isEmpty {
                Section {
                    SpecialtyChoiceNotice(count: layout.needsChoice.count) {
                        showsSpecialtySetup = true
                    }
                }
            }
            ForEach(Array(layout.toMake.enumerated()), id: \.element.id) { index, group in
                Section {
                    GroceryBatchRow(
                        batch: group.batch,
                        canMake: model.canChangeSpecialties,
                        isWorking: model.isChangingSpecialty(withID: group.batch.specialtyID)
                    ) {
                        confirmingBatch = group.batch
                    }
                    ForEach(group.ingredients) { item in
                        itemRow(item)
                    }
                } header: {
                    DSSectionHeader {
                        if index == 0 {
                            Text("Make This Week")
                        }
                    }
                } footer: {
                    DSSectionFooter {
                        if !group.ingredients.isEmpty {
                            Text("The items above are only for making \(group.batch.specialtyName).")
                        }
                    }
                }
            }
            if !layout.alreadyMade.isEmpty {
                Section {
                    ForEach(layout.alreadyMade) { batch in
                        GroceryMadeBatchRow(batch: batch)
                    }
                } header: {
                    DSSectionHeader { Text("Already Made") }
                }
            }
            if !pendingItems.isEmpty {
                Section {
                    ForEach(pendingItems, id: \.self) { item in
                        Text(UsualsText.nameAndCount(item.name, count: item.count))
                            .swipeActions(edge: .trailing) {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    if let householdID = households.current?.household.id {
                                        usuals?.removePending(item, week: model.week, householdID: householdID)
                                    }
                                }
                            }
                    }
                } header: {
                    DSSectionHeader {
                        Text("Added Offline")
                    }
                } footer: {
                    DSSectionFooter {
                        Text("These go on the list when you’re back online.")
                    }
                }
            }
            ForEach(layout.categories) { category in
                Section(category.title) {
                    ForEach(category.items) { item in
                        itemRow(item)
                    }
                }
            }
            // What the week leaves out stays visible, struck through, so the list never
            // disagrees with the recipes about what they call for — and it can be put back here.
            if !model.skippedItems.isEmpty {
                Section {
                    ForEach(model.skippedItems) { item in
                        LeftOutItemRow(
                            item: item, canPutBack: model.canPutBack(item), isWorking: model.isSkipping(item)
                        ) {
                            Task { await model.putBack(item) }
                        }
                    }
                    Button {
                        showsSkipped = true
                    } label: {
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                                    Text("Skipped Items")
                                    Text("Things you already have or chose not to buy")
                                        .font(.footnote)
                                }
                            } icon: {
                                Image(systemName: "cart.badge.minus")
                            }
                            .font(.subheadline)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(DS.Colors.quietText)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.Colors.secondaryText)
                } header: {
                    DSSectionHeader {
                        Text("Skipped")
                    }
                } footer: {
                    DSSectionFooter {
                        Text("The recipes still call for these. You’re just not buying them.")
                    }
                }
            }
        }
        .refreshable {
            // Items added offline go first, so the list that comes back has them.
            await usuals?.flush()
            await model.load()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            GroceryPurchaseBanner(model: model)
        }
    }

    private func itemRow(_ item: GroceryItem) -> some View {
        GroceryItemRow(
            item: item,
            isChecked: model.isChecked(item),
            isExpanded: expandedBinding(for: item.ingredientKey),
            canChooseSpecialty: model.canChangeSpecialties,
            isChangingSpecialty: item.specialtyDetail.map { model.isChangingSpecialty(withID: $0.id) } ?? false,
            toggle: {
                model.toggle(item)
                events.groceryItemChecked(item, checked: model.isChecked(item), week: model.week)
            },
            choose: {
                picker = item.specialtyDetail
            }
        )
        // A paired grocery item is the household's own add-on, so it can be taken back off
        // the week. Ingredients a recipe needs can't: removing the meal does that.
        .swipeActions(edge: .trailing) {
            ForEach(removableExtras(item)) { extra in
                Button("Remove", systemImage: "trash", role: .destructive) {
                    remove(extra)
                }
            }
        }
        // Skipping is the opposite edge from removing, because it means something else: the
        // recipe still wants the ingredient, this household just never buys it.
        .swipeActions(edge: .leading) {
            if model.canSkip {
                Button("Never Buy", systemImage: "nosign") {
                    Task { await model.skip(item, scope: .always) }
                }
                .tint(.orange)
                Button("Skip Once", systemImage: "calendar") {
                    Task { await model.skip(item, scope: .week) }
                }
                .tint(.gray)
            }
        }
        .contextMenu {
            if model.canSkip {
                // "Just this dish": left out of one meal, and still bought for the others.
                ForEach(item.recipes) { recipe in
                    Button("Skip in \(recipe.name)", systemImage: "fork.knife") {
                        Task { await model.skip(item, scope: .recipe, recipeID: recipe.id) }
                    }
                }
                Button("Skip Just This Week", systemImage: "calendar") {
                    Task { await model.skip(item, scope: .week) }
                }
                Button("Never Buy \(item.name)", systemImage: "nosign") {
                    Task { await model.skip(item, scope: .always) }
                }
            }
            ForEach(removableExtras(item)) { extra in
                // A recipe put on the list goes as a whole: every item it added comes off.
                Button(
                    extra.origin == .listedRecipe
                        ? String(localized: "Remove This Recipe’s Items") : String(localized: "Remove from This Week"),
                    systemImage: "trash", role: .destructive
                ) {
                    remove(extra)
                }
            }
        }
    }

    /// The pairing extras and added items this member may take off the list.
    private func removableExtras(_ item: GroceryItem) -> [GroceryExtra] {
        var out: [GroceryExtra] = []
        if canEditPlan, !pairings.isForbidden {
            out += item.pairingExtras
        }
        if canAddItems {
            out += item.addedExtras + item.listedRecipeExtras
        }
        return out
    }

    private func remove(_ extra: GroceryExtra) {
        Task {
            do {
                if extra.origin == .added || extra.origin == .listedRecipe {
                    guard let usuals, let householdID = households.current?.household.id else { return }
                    try await usuals.remove(itemID: extra.id, week: model.week, householdID: householdID)
                } else {
                    try await pairings.removeGroceryItem(id: extra.id)
                }
                await model.load()
            } catch is CancellationError {
                return
            } catch {
                removeError = HouseholdStore.message(for: error)
            }
        }
    }

    private func expandedBinding(for key: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(key) },
            set: { isExpanded in
                if isExpanded {
                    expanded.insert(key)
                } else {
                    expanded.remove(key)
                }
            })
    }
}

private struct GroceryItemRow: View {
    let item: GroceryItem
    let isChecked: Bool
    @Binding var isExpanded: Bool
    let canChooseSpecialty: Bool
    let isChangingSpecialty: Bool
    let toggle: () -> Void
    let choose: () -> Void

    private var amount: String? {
        GroceryListText.amountText(for: item)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                Button(action: toggle) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isChecked ? AnyShapeStyle(.tint) : AnyShapeStyle(DS.Colors.secondaryText))
                            .font(.title3)
                        VStack(alignment: .leading, spacing: DS.Space.hairline) {
                            Text(item.name)
                                .strikethrough(isChecked)
                                .foregroundStyle(
                                    isChecked || item.status != .toBuy ? DS.Colors.secondaryText : .primary)
                            if let amount {
                                Text(amount)
                                    .font(.subheadline)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                            if let alsoCalled = item.alsoCalledText {
                                Text(alsoCalled)
                                    .font(.footnote)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                            // Some at home, not enough: the amount above is the rest.
                            if let onHand = item.onHandText {
                                Label(onHand, systemImage: "house")
                                    .font(.footnote)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                            ForEach(Array(item.via.enumerated()), id: \.offset) { _, via in
                                Text(via.text)
                                    .font(.footnote)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                            // What put the line on the list besides a recipe, such as an
                            // accepted pairing. Read the same way as `via`.
                            ForEach(item.extras) { extra in
                                Text(extra.text)
                                    .font(.footnote)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                            statusLabel
                        }
                        // Keeps secondary text gray inside the Button.
                        .foregroundStyle(Color.primary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityAddTraits(isChecked ? .isSelected : [])
                .accessibilityHint(isChecked ? "Unchecks the item" : "Checks off the item")

                if !item.recipes.isEmpty {
                    Button {
                        withAnimation { isExpanded.toggle() }
                    } label: {
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .foregroundStyle(DS.Colors.secondaryText)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isExpanded ? "Hide Recipes" : "Show Recipes")
                }
            }
            if item.needsSpecialtyChoice, let specialty = item.specialtyDetail {
                specialtyPrompt(specialty)
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    ForEach(item.recipes) { recipe in
                        Label(recipe.name, systemImage: "fork.knife")
                    }
                }
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
                .padding(.leading, 36)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Used in \(item.recipes.map(\.name).formatted(.list(type: .and)))")
            }
        }
    }

    private func specialtyPrompt(_ specialty: GrocerySpecialty) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Label(specialty.text, systemImage: "sparkles")
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
            if canChooseSpecialty {
                if isChangingSpecialty {
                    HStack(spacing: DS.Space.xs) {
                        ProgressView()
                        Text("Saving your choice…")
                            .font(.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Button("Choose", action: choose)
                        .buttonStyle(.dsSecondary(.small))
                        .accessibilityLabel("Choose an Option for \(specialty.name)")
                }
            }
        }
        .padding(.leading, 36)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch item.status {
        case .pantryHint:
            Text("Pantry staple, check before buying")
                .font(.caption)
                .foregroundStyle(DS.Colors.secondaryText)
        case .inPantry where item.isHouseMade:
            Label("In pantry (house-made)", systemImage: "house.fill")
                .font(.caption)
                .foregroundStyle(.tint)
        case .inPantry:
            Label("In your pantry", systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(.tint)
        case .fromFreezer:
            // The line stays on the list rather than disappearing like a pantry
            // one: somebody has to take it out of the freezer in time.
            Label("Grab from the freezer", systemImage: "snowflake")
                .font(.caption)
                .foregroundStyle(.tint)
        default:
            EmptyView()
        }
    }

    private var accessibilityLabel: String {
        var parts = [item.name]
        if let amount {
            parts.append(amount)
        }
        if let alsoCalled = item.alsoCalledText {
            parts.append(alsoCalled)
        }
        if let onHand = item.onHandText {
            parts.append(onHand)
        }
        parts += item.via.map(\.text)
        parts += item.extras.map(\.text)
        switch item.status {
        case .pantryHint: parts.append(String(localized: "Pantry staple"))
        case .inPantry where item.isHouseMade: parts.append(String(localized: "In pantry, house-made"))
        case .inPantry: parts.append(String(localized: "In your pantry"))
        case .fromFreezer: parts.append(String(localized: "Grab from the freezer"))
        default: break
        }
        return parts.joined(separator: ", ")
    }
}

/// A left-out ingredient on the list: struck through, with how much the recipes wanted and why
/// it isn't bought, and a way to put it back.
struct LeftOutItemRow: View {
    let item: GroceryItem
    let canPutBack: Bool
    let isWorking: Bool
    let putBack: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Image(systemName: "minus.circle")
                .foregroundStyle(DS.Colors.secondaryText)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(item.name)
                    .strikethrough()
                    .foregroundStyle(DS.Colors.secondaryText)
                if let amount = GroceryListText.amountText(for: item) {
                    Text(amount)
                        .font(.subheadline)
                        .strikethrough()
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                if let alsoCalled = item.alsoCalledText {
                    Text(alsoCalled)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                if let text = item.skipText {
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                [item.name, String(localized: "skipped"), item.alsoCalledText, item.skipText]
                    .compactMap { $0 }.joined(separator: ". "))
            Spacer(minLength: 0)
            if isWorking {
                ProgressView()
            } else if canPutBack {
                Button("Put Back", action: putBack)
                    .buttonStyle(.dsSecondary(.small))
                    .accessibilityLabel("Put \(item.name) Back")
            }
        }
    }
}

private struct SkippedEntriesNotice: View {
    let skipped: [GrocerySkippedEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Label(
                skipped.count == 1
                    ? String(localized: "1 recipe isn’t included")
                    : String(localized: "\(skipped.count) recipes aren’t included"),
                systemImage: "exclamationmark.triangle.fill"
            )
            .symbolRenderingMode(.multicolor)
            .font(.subheadline.weight(.semibold))
            ForEach(skipped) { entry in
                Text("\(entry.recipeName): \(entry.reason.explanation)")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        GroceryListContent(
            model: .preview(session: session, list: PlanPreviewData.groceryList, checked: ["garlic"]))
    }
    .environment(EventReporter.preview(session: session))
    .environment(HouseholdPreviewData.store(session: session))
    .environment(SpecialtyPreviewData.store(session: session))
}
