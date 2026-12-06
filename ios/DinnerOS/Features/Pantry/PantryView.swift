import SwiftUI

/// The Pantry tab: what the household has at home, grouped by aisle, searchable, and quick
/// to update after cooking or shopping.
///
/// Editing is hidden without `pantry.edit`. That's a convenience only: the API checks every
/// change and answers `403` if a hidden rule applies.
struct PantryView: View {
    @Environment(PantryStore.self) private var pantry
    @Environment(ThawStore.self) private var thaw
    @Environment(HouseholdStore.self) private var households
    @Environment(AuthSession.self) private var session
    /// Optional so previews needn't supply one. The prep checklist belongs to the Shop tab's
    /// store, but putting the groceries away is a pantry errand too.
    @Environment(ShoppingStore.self) private var shopping: ShoppingStore?
    /// "Keep what's left?" for what was just bought (build 124).
    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?

    @State private var searchText = ""
    @State private var statusFilter: PantryStatusFilter = .all
    @State private var editMode: EditMode = .inactive
    @State private var selection: Set<String> = []
    @State private var sheet: Sheet?
    /// The More card, and where its button is (`DSMenuPopover`).
    @State private var showsMore = false
    @State private var moreAnchor: CGRect = .zero
    @State private var isWorking = false
    @State private var actionError: String?
    @State private var bulkOutcome: PantryBulkOutcome?

    private enum Sheet: Identifiable {
        case add
        case edit(PantryItem)
        case lowStockSettings
        case specialties
        case prep

        var id: String {
            switch self {
            case .add: "add"
            case .edit(let item): "edit-\(item.id)"
            case .lowStockSettings: "low-stock-settings"
            case .specialties: "specialties"
            case .prep: "prep"
            }
        }
    }

    private var householdID: String? {
        households.current?.household.id
    }

    private var canEdit: Bool {
        households.access?.can(.pantryEdit) == true
    }

    private var isSelecting: Bool {
        editMode.isEditing
    }

    /// Something is typed in the search field.
    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sections: [PantrySection] {
        PantryList.sections(pantry.items, search: searchText, status: statusFilter)
    }

    var body: some View {
        content
            .tabBarEdge(DS.Colors.groupedBackground)
            .tabHeader(String(localized: "Pantry"))
            .dsMenuPopover(isPresented: $showsMore, anchor: moreAnchor, items: moreItems)
            // Bell, +, more (`TabHeader`): the bell's modifier outside the tab's own toolbar.
            .toolbar { toolbar }
            .notificationsToolbar(isHidden: isSelecting)
            .navigationDestination(for: PantryItemRoute.self) { route in
                PantryItemDetailView(itemID: route.itemID)
            }
            .environment(\.editMode, $editMode)
            .task(id: householdID) {
                endSelection()
                guard let householdID else { return }
                await pantry.activate(householdID: householdID)
                await thaw.activate(householdID: householdID)
                await leftovers?.load(householdID: householdID)
            }
            .onChange(of: canEdit) { _, canEdit in
                if !canEdit {
                    endSelection()
                    sheet = nil
                }
            }
            .dsSheet(item: $sheet) { sheet in
                switch sheet {
                case .add: PantryAddSheet()
                case .edit(let item): PantryEditSheet(item: item)
                case .lowStockSettings: PantryThresholdSheet()
                case .specialties: SpecialtyIngredientsSheet()
                case .prep: PrepSessionSheet()
                }
            }
            .alert(
                "Couldn’t Update the Pantry",
                isPresented: Binding(presenting: $actionError),
                presenting: actionError
            ) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
            .alert(
                "Some Items Were Already Gone",
                isPresented: Binding(presenting: $bulkOutcome),
                presenting: bulkOutcome
            ) { _ in
                Button("OK") {}
            } message: { outcome in
                Text(outcome.summary)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch pantry.phase {
        case .idle, .loading:
            ProgressView("Loading pantry…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Load the Pantry", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await pantry.retry() }
                }
                .buttonStyle(.dsPrimary(.small))
            }
        case .loaded:
            list
        }
    }

    /// On a phone the search field always shows under the title. Left to hide on scroll, it came
    /// up folded away on the Duo in dark mode (Hark's build 123 review, round 12): the drawer hides
    /// whenever the list opens already moved, so it depended on how the list first laid out, not
    /// on the colors. An iPad keeps its search button in the bar.
    @MainActor static var searchPlacement: SearchFieldPlacement {
        UIDevice.current.userInterfaceIdiom == .pad ? .automatic : .navigationBarDrawer(displayMode: .always)
    }

    private var list: some View {
        let visibleSections = sections
        return List(selection: $selection) {
            if let refreshError = pantry.refreshError {
                FormErrorLabel(message: refreshError)
            }
            // Above the pantry itself: it is today's errand, and it has a deadline. A search is
            // for the pantry's items, so the cards step aside while one is typed: searching
            // "Sour cream" showed the freeze card above the result (Merrill, 1.0).
            if !isSearching {
                ThawReminderSection(items: thaw.items, dismiss: thaw.dismiss)
                    .selectionDisabled()
            }
            // The week's bulk packs are not in the pantry yet, which is exactly why the offer
            // to put them away belongs here as well as on the Shop tab.
            if !isSearching, canEdit, let prep = shopping?.prepSession, prep.hasWork {
                PrepSessionBanner(session: prep) { sheet = .prep }
                    .selectionDisabled()
            }
            // What was just bought that might not be worth keeping: a can that can't be sealed
            // again, something for one recipe (build 124).
            KeepWhatsLeftSection(inList: true, search: searchText)
                .selectionDisabled()
            // A list row, not a top safe-area inset: an inset hides the large navigation title.
            if !pantry.items.isEmpty {
                statusPicker
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .selectionDisabled()
            }
            ForEach(visibleSections) { section in
                Section(section.title) {
                    ForEach(section.items) { item in
                        row(for: item)
                    }
                }
            }
            if !visibleSections.isEmpty {
                Section {
                } footer: {
                    PantryBestByDisclaimer()
                }
            }
        }
        .listStyle(.insetGrouped)
        // One gray from edge to edge: an empty list drew its own white slab in the iPad's
        // centered column (Hark's review, build 122 round 4).
        .scrollContentBackground(.hidden)
        // A centered column on an iPad, like the Shop list (Hark's review item 16).
        .dsReadableForm()
        .searchable(text: $searchText, placement: Self.searchPlacement, prompt: "Search pantry")
        // The title and search on a solid bar: the list's rows showed through the system's edge.
        .dsSolidHeader()
        .overlay {
            if visibleSections.isEmpty {
                emptyState
            }
        }
        .refreshable {
            await pantry.refresh()
            await thaw.load()
            if let householdID { await leftovers?.load(householdID: householdID) }
        }
        .disabled(isWorking)
        .overlay {
            if isWorking {
                ProgressView()
                    .controlSize(.large)
            }
        }
    }

    private var statusPicker: some View {
        Picker("Show", selection: $statusFilter) {
            ForEach(PantryStatusFilter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .padding(.vertical, DS.Space.xxs)
    }

    @ViewBuilder
    private func row(for item: PantryItem) -> some View {
        if canEdit && !isSelecting {
            Button {
                sheet = .edit(item)
            } label: {
                PantryItemRow(item: item)
            }
            .accessibilityHint("Edit this item.")
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if item.status != .out {
                    Button("Out", systemImage: "xmark.circle") { mark(item, .out) }
                        .tint(.red)
                }
                if item.status != .low {
                    Button("Low", systemImage: "battery.25percent") { mark(item, .low) }
                        .tint(.orange)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if item.status != .inStock {
                    Button("In Stock", systemImage: "checkmark.circle") { mark(item, .inStock) }
                        .tint(DS.Colors.success)
                }
            }
            .tag(item.id)
        } else if isSelecting {
            PantryItemRow(item: item)
                .tag(item.id)
        } else {
            // Members who can't edit still see the estimate and purchases.
            NavigationLink(value: PantryItemRoute(itemID: item.id)) {
                PantryItemRow(item: item)
            }
            .tag(item.id)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let search = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if pantry.items.isEmpty {
            ContentUnavailableView {
                Label("Your Pantry Is Empty", systemImage: "cabinet")
            } description: {
                if canEdit {
                    // Two short lines, each of which fits on its own, so no word is left alone
                    // on the last line (build 121, review 2).
                    Text("Add what you keep at home.\nGrocery lists will skip it.")
                } else {
                    Text("No one in this household has added pantry items yet.")
                }
            } actions: {
                if canEdit {
                    Button("Add Common Staples") { addStaples() }
                        .buttonStyle(.dsPrimary(.small))
                    Button("Add an Item") { sheet = .add }
                }
            }
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            ContentUnavailableView {
                if statusFilter == .low {
                    Label("Nothing Is Running Low", systemImage: "checkmark.circle")
                } else {
                    Label("Nothing Is Out", systemImage: "checkmark.circle")
                }
            } actions: {
                Button("Show All Items") { statusFilter = .all }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if canEdit && pantry.phase == .loaded {
            if isSelecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(allVisibleSelected ? "Deselect All" : "Select All") { toggleSelectAll() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { endSelection() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    bulkButton(.inStock)
                    Spacer()
                    bulkButton(.low)
                    Spacer()
                    bulkButton(.out)
                }
            } else {
                if !pantry.items.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Select") {
                            withAnimation { editMode = .active }
                        }
                        .accessibilityHint("Select several items to change their status together.")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Item", systemImage: TabHeader.addSystemImage) { sheet = .add }
                }
            }
        }
        if !isSelecting && pantry.phase == .loaded {
            ToolbarItem(placement: .topBarTrailing) {
                // An opaque card, like the recipe page's (`DSMenuPopover`, Hark's review item 11).
                DSMenuButton(isPresented: $showsMore, anchor: $moreAnchor)
            }
        }
    }

    private var moreItems: [DSMenuItem] {
        [
            DSMenuItem(
                title: String(localized: "Low-Stock Alerts…"), systemImage: "gauge.with.dots.needle.33percent"
            ) { sheet = .lowStockSettings },
            DSMenuItem(
                title: String(localized: "Specialty Ingredients…"), systemImage: "takeoutbag.and.cup.and.straw"
            ) { sheet = .specialties },
        ]
    }

    private func bulkButton(_ status: PantryStatus) -> some View {
        Button(status.title) { applyToSelection(status) }
            .disabled(selection.isEmpty || isWorking)
            .accessibilityLabel("Mark Selected Items \(status.title)")
    }

    // MARK: - Selection

    private var visibleIDs: [String] {
        sections.flatMap { $0.items.map(\.id) }
    }

    private var allVisibleSelected: Bool {
        let visible = visibleIDs
        return !visible.isEmpty && visible.allSatisfy(selection.contains)
    }

    private func toggleSelectAll() {
        selection = allVisibleSelected ? [] : Set(visibleIDs)
    }

    private func endSelection() {
        selection = []
        withAnimation { editMode = .inactive }
    }

    // MARK: - Actions

    private func mark(_ item: PantryItem, _ status: PantryStatus) {
        perform { try await pantry.setStatus(of: item, to: status) }
    }

    private func applyToSelection(_ status: PantryStatus) {
        let ids = pantry.items.map(\.id).filter(selection.contains)
        perform {
            let outcome = try await pantry.setStatus(ofItemsWithIDs: ids, to: status)
            endSelection()
            if outcome.missingCount > 0 {
                bulkOutcome = outcome
            }
        }
    }

    private func addStaples() {
        perform { try await pantry.addDefaultStaples() }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            isWorking = true
            defer { isWorking = false }
            do {
                try await action()
            } catch is CancellationError {
                // Nothing to report.
            } catch {
                // After a sign-out the root view replaces this screen, so no error is shown.
                guard session.currentUser != nil else { return }
                actionError = HouseholdStore.message(for: error)
                if (error as? APIError)?.status == 403 {
                    // The role changed elsewhere; reload it so the screen matches.
                    await households.load()
                }
            }
        }
    }
}

/// Sample data for SwiftUI previews. Not DEBUG-only because `#Preview` bodies are
/// type-checked in Release builds too.
enum PantryPreviewData {
    static let estimate = PantryEstimate(
        cycleID: "cycle-1", cycleSource: "grocery_list", cycleStartedAt: .now.addingTimeInterval(-5 * 86_400),
        adjustedAt: nil, unit: "cup", startAmount: PantryAmount(quantity: "2", quantityValue: 2),
        remaining: PantryAmount(quantity: "31/50", quantityValue: 0.62), percentRemaining: 31, percentUsed: 69,
        recipeUse: PantryRecipeUse(count: 2, quantity: "3/4", quantityValue: 0.75),
        otherUse: PantryAmount(quantity: "63/100", quantityValue: 0.63),
        dailyRate: PantryDailyRate(quantity: "1/8", quantityValue: 0.125, basedOnSegments: 3), skippedRecipes: 1,
        lowThresholdPercent: 80, thresholdSource: .household, belowThreshold: false,
        summary: "About 31% left: 2 recipes used 3/4 cup, plus about 1/8 cup a day of other use.", estimatedAt: .now)

    static let items: [PantryItem] = [
        item(
            id: "p1", name: "Olive Oil", category: "pantry", quantity: "31/50", value: 0.62, unit: "cup", staple: true,
            estimate: estimate),
        item(id: "p2", name: "Carrots", category: "produce", status: .low, statusSource: .estimate),
        item(id: "p3", name: "Za’atar", category: "spices", status: .out),
        item(
            id: "p4", name: "Greek Yogurt", category: "dairy-eggs", quantity: "2", value: 2, unit: "cup",
            expiresOn: PantryDate.string(from: .now.addingTimeInterval(2 * 86_400), timeZone: .autoupdatingCurrent)),
    ]

    static func store(session: AuthSession) -> PantryStore {
        .preview(session: session, items: items, householdID: HouseholdPreviewData.household.id)
    }

    private static func item(
        id: String, name: String, category: String, quantity: String? = nil, value: Double? = nil,
        unit: String? = nil, status: PantryStatus = .inStock, staple: Bool = false, expiresOn: String? = nil,
        statusSource: PantryStatusSource = .person, estimate: PantryEstimate? = nil
    ) -> PantryItem {
        PantryItem(
            id: id, householdID: HouseholdPreviewData.household.id, ingredientID: nil, key: name.lowercased(),
            displayName: name, category: category, quantity: quantity, quantityValue: value, unit: unit,
            status: status, isStaple: staple, expiresOn: expiresOn, note: "", updatedBy: "user-ada",
            createdAt: .now, updatedAt: .now, statusSource: statusSource, estimate: estimate)
    }
}

#Preview("Loaded") {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        PantryView()
    }
    .environment(session)
    .environment(HouseholdPreviewData.store(session: session))
    .environment(PantryPreviewData.store(session: session))
    .environment(NotificationPreviewData.store(session: session))
}

#Preview("Empty") {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        PantryView()
    }
    .environment(session)
    .environment(HouseholdPreviewData.store(session: session))
    .environment(PantryStore.preview(session: session))
    .environment(ThawStore.preview(session: session, due: nil))
    .environment(NotificationStore.preview(session: session))
}
