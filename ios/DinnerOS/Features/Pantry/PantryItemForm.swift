import SwiftUI

/// The shared form sections for a pantry item's amount, status, staple flag, where it's kept
/// and its best-by date, and note.
struct PantryItemFields: View {
    @Binding var draft: PantryItemDraft
    /// The food, for its recommended best-by date.
    var name: String = ""
    var category: String? = nil
    /// Focus for the Amount field, so the add sheet can move there from the name.
    var amountFocus: FocusState<Bool>.Binding?

    @Environment(PantryStore.self) private var pantry
    @State private var suggestion: ShelfLifeSuggestion?

    private var lookupKey: String {
        "\(name)|\(category ?? "")|\(draft.storage.rawValue)|\(draft.storedOnString())"
    }

    var body: some View {
        // Amount right under the name, so the next field shows above the keyboard while the name
        // is typed (it sat under the keyboard's Done on a small iPhone, Hark's build 123 review).
        // The unit shares its row, so the help under it clears Done too (round 10, item 5).
        Section {
            HStack(spacing: DS.Space.m) {
                TextField(
                    "Amount", text: Binding(get: { draft.quantityText }, set: { draft.typeAmount($0) }),
                    prompt: Text(draft.allowsAmount ? "For example, 1 1/2" : "Enter an amount")
                )
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .modifier(OptionalFocus(binding: amountFocus))
                .accessibilityIdentifier("pantry.amount")
                Picker("Unit", selection: $draft.unit) {
                    ForEach(PantryUnit.options(including: draft.unit), id: \.self) { code in
                        Text(PantryUnit.pickerLabel(code)).tag(code)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("pantry.unit")
            }
            if draft.allowsAmount, let error = draft.quantityError {
                FormErrorLabel(message: error)
            }
        } header: {
            DSSectionHeader {
                Text("Amount")
            }
        } footer: {
            DSSectionFooter {
                if draft.allowsAmount {
                    Text("Optional. Leave it empty if you didn’t measure.")
                        .accessibilityIdentifier("pantry.amountHelp")
                } else {
                    Text("Out. Type an amount and it’s back in stock.")
                        .accessibilityIdentifier("pantry.amountHelp")
                }
            }
        }

        Section {
            Picker("Status", selection: Binding(get: { draft.status }, set: { draft.setStatus($0) })) {
                ForEach(PantryStatus.allCases) { status in
                    Text(status.title).tag(status)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            DSSectionHeader { Text("Status") }
        }

        Section {
            Toggle("Staple", isOn: $draft.isStaple)
        } footer: {
            DSSectionFooter {
                Text("Staples are things you always keep, like salt and oil.")
            }
        }

        Section {
            Picker("Kept In", selection: storageBinding) {
                ForEach(PantryStorage.choices, id: \.self) { storage in
                    Text(storage.title).tag(storage)
                }
            }
            .pickerStyle(.segmented)
            DatePicker("Put Away", selection: $draft.storedOn, in: ...Date.now, displayedComponents: .date)
            if draft.hasExpiry {
                DatePicker("Best by", selection: $draft.expiryDate, displayedComponents: .date)
            } else {
                LabeledContent("Best by") {
                    if let suggestion,
                        let date = PantryDate.date(from: suggestion.bestBy, timeZone: .autoupdatingCurrent)
                    {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                    } else {
                        Text(name.isEmpty ? "Add a name first" : "…")
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                }
            }
            Toggle("Pick My Own Date", isOn: $draft.hasExpiry.animation())
        } header: {
            DSSectionHeader {
                Text("Storage")
            }
        } footer: {
            DSSectionFooter {
                if !draft.hasExpiry, let suggestion {
                    Text(suggestion.explanation)
                }
            }
        }
        .task(id: lookupKey) { await lookUp() }

        Section {
            TextField("Note", text: $draft.note, prompt: Text("Optional"), axis: .vertical)
                .lineLimit(1...4)
                .accessibilityIdentifier("pantry.note")
            if let error = draft.noteError {
                FormErrorLabel(message: error)
            }
        } header: {
            DSSectionHeader {
                Text("Note")
            }
        } footer: {
            PantryBestByDisclaimer()
                .padding(.top, DS.Space.m)
        }
    }

    /// Choosing a place marks it as the member's choice, so a suggestion won't move it.
    private var storageBinding: Binding<PantryStorage> {
        Binding(
            get: { draft.storage },
            set: {
                draft.storage = $0
                draft.storageChosen = true
            })
    }

    /// The recommended best-by date for what's typed, where it's kept, and when it went there.
    /// Until the member picks a place, the food's usual place is used ("Carrots" go in the
    /// fridge).
    private func lookUp() async {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            suggestion = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let found = await pantry.shelfLife(
            name: name, category: category, storage: draft.storage, storedOn: draft.storedOnString())
        guard !Task.isCancelled else { return }
        if let found, !draft.storageChosen, let usual = found.usualStorage, usual != draft.storage {
            // The next lookup, for the usual place, fills the date in.
            draft.storage = usual
            return
        }
        suggestion = found
    }
}

/// Focuses a field when the caller passed a binding; does nothing otherwise.
private struct OptionalFocus: ViewModifier {
    let binding: FocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding)
        } else {
            content
        }
    }
}

/// "These are recommended best-by dates. Use your best judgment."
struct PantryBestByDisclaimer: View {
    var body: some View {
        Text(
            "These are recommended best-by dates from USDA FoodKeeper. Use your best judgment."
        )
        .font(DS.Typography.footnote)
        .foregroundStyle(DS.Colors.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Edits one item, restocks it, or deletes it, and shows its usage estimate and purchases.
struct PantryEditSheet: View {
    @Environment(PantryStore.self) private var pantry
    @Environment(\.dismiss) private var dismiss

    /// The item the draft started from; changes are computed against it.
    @State private var item: PantryItem
    @State private var draft: PantryItemDraft
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var isConfirmingDelete = false
    @State private var isRestocking = false

    init(item: PantryItem) {
        _item = State(initialValue: item)
        _draft = State(initialValue: PantryItemDraft(item: item))
    }

    private var hasChanges: Bool {
        (try? draft.changes(from: item))?.isEmpty == false
    }

    /// The item as the store has it now, so the estimate stays current after a restock.
    private var current: PantryItem {
        pantry.items.first { $0.id == item.id } ?? item
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        FormErrorLabel(message: errorMessage)
                    }
                }
                Section {
                    Button {
                        isRestocking = true
                    } label: {
                        DSIconRow(systemImage: "cart.badge.plus") { Text("Restock / I Bought This") }
                    }
                } footer: {
                    DSSectionFooter {
                        Text("Records a purchase. The estimate starts over from the amount you bought.")
                    }
                }
                PantryItemFields(draft: $draft, name: item.displayName, category: item.category)
                PantryAlsoCountsAsSection(names: $draft.alsoCountsAs)
                // Keep what's left after cooking, ask, or toss it (build 124).
                PantryLeftoversSection(name: item.displayName)
                PantryThresholdFields(draft: $draft, householdPercent: pantry.settings?.lowThresholdPercent)
                PantryUsageSections(item: current, canRecordUse: true)
                Section {
                    Button("Delete from Pantry", role: .destructive) {
                        isConfirmingDelete = true
                    }
                }
            }
            .keyboardDismissal(showsDone: !PantrySheetLayout.isPad)
            .dsReadableForm()
            .dsKeyboardBar(color: DS.Colors.groupedBackground)
            // Cancel and Save stay put as the long form scrolls (on iPhone Duo's cover screen the
            // bar slid away with them), and rows fade out under it (build 122 round 4).
            .dsSolidBarFade(color: DS.Colors.groupedBackground)
            .task {
                if pantry.settings == nil {
                    _ = try? await pantry.loadSettings()
                }
            }
            .onChange(of: draft.usesHouseholdThreshold) { _, usesHousehold in
                // Turning the override on starts from the household's threshold.
                if !usesHousehold, item.lowThresholdPercent == nil, let percent = pantry.settings?.lowThresholdPercent {
                    draft.lowThresholdPercent = percent
                }
            }
            .dsSheet(isPresented: $isRestocking) {
                PantryRestockSheet(item: current) { updated in
                    // Without edits in progress the form shows the restocked item. With edits,
                    // the draft keeps its base so only the member's own changes are sent.
                    if !hasChanges {
                        item = updated
                        draft = PantryItemDraft(item: updated)
                    }
                }
            }
            .navigationTitle(item.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!draft.isValid || !hasChanges || isSaving)
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .confirmationDialog(
                Text("Delete \(item.displayName)?"),
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { delete() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Grocery lists will stop treating it as at home.")
            }
        }
        .presentationSizing(.page)
    }

    private func save() {
        run {
            try await pantry.update(item, changes: try draft.changes(from: item))
        }
    }

    private func delete() {
        run {
            try await pantry.delete(item)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            isSaving = true
            defer { isSaving = false }
            do {
                try await action()
                dismiss()
            } catch is CancellationError {
                // Nothing to report.
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }
}

/// Other ingredients one item counts as: a jar of "Thyme" kept dried answers for a recipe's
/// "Dried Thyme", so the list doesn't buy what's already here.
struct PantryAlsoCountsAsSection: View {
    @Binding var names: [String]

    @State private var newName = ""
    static let maxNames = 10

    private var trimmed: String {
        newName.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var body: some View {
        Section {
            ForEach(names, id: \.self) { name in
                Text(name)
            }
            .onDelete { names.remove(atOffsets: $0) }
            if names.count < Self.maxNames {
                HStack {
                    TextField("Add a name", text: $newName)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(trimmed.isEmpty)
                }
            }
        } header: {
            DSSectionHeader {
                Text("Also Counts As")
            }
        } footer: {
            DSSectionFooter {
                Text(
                    "Recipes that call for these use this item, like Dried Thyme for a jar of thyme. Swipe to remove one."
                )
            }
        }
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
        names = PantryItemDraft.cleaned(names + [trimmed])
        newName = ""
    }
}

/// How the pantry's sheets fit the device.
enum PantrySheetLayout {
    /// On iPad the keyboard has its own hide key, and a Done above it floated outside the sheet.
    @MainActor static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
}

/// Adds an ingredient, suggesting catalog matches while the name is typed.
struct PantryAddSheet: View {
    /// Told about the item once it's added (Ingredients to Use Up picks it).
    var onAdded: ((PantryItem) -> Void)?

    @Environment(PantryStore.self) private var pantry
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var chosen: CatalogIngredient?
    /// A name the user chose to add as typed, which hides the suggestions.
    @State private var confirmedName: String?
    @State private var draft = PantryItemDraft()
    @State private var suggestions: IngredientSuggestions?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool
    @FocusState private var isAmountFocused: Bool

    init() {}

    /// Opens with `initialName` filled in, as typed ("asparagus" reads "Asparagus"), so only the
    /// amount and unit are left; `onAdded` gets the saved item.
    init(initialName: String, onAdded: ((PantryItem) -> Void)? = nil) {
        let trimmed = initialName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.prefix(1).localizedUppercase + trimmed.dropFirst()
        _name = State(initialValue: name)
        _confirmedName = State(initialValue: name.isEmpty ? nil : name)
        self.onAdded = onAdded
    }

    /// How long the sheet takes to come up before the name takes the keyboard.
    private static let focusDelay: Duration = .milliseconds(450)

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The chosen catalog ingredient, as long as the name still matches it.
    private var selectedIngredient: CatalogIngredient? {
        chosen?.name == trimmedName ? chosen : nil
    }

    private var showsSuggestions: Bool {
        selectedIngredient == nil && confirmedName != trimmedName
            && trimmedName.count >= IngredientSuggestions.minimumQueryLength
    }

    /// The name to date: once it's chosen from the catalog, confirmed, or not being searched.
    private var nameIsSettled: Bool {
        selectedIngredient != nil || confirmedName == trimmedName || trimmedName.count >= 3
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && trimmedName.count <= PantryItemDraft.maxNameLength && draft.isValid && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section {
                        FormErrorLabel(message: errorMessage)
                    }
                }
                Section {
                    TextField("Name", text: $name, prompt: Text("For example, olive oil"))
                        .focused($isNameFocused)
                        .accessibilityIdentifier("pantry.name")
                        .textInputAutocapitalization(.words)
                        .submitLabel(.next)
                        .onSubmit {
                            if selectedIngredient == nil { confirmedName = trimmedName }
                            // On to the amount, which the form scrolls above the keyboard.
                            isAmountFocused = true
                        }
                } footer: {
                    // No "Ingredient" heading: the title and the example say what goes here, and
                    // its room lets the Amount field and its help show above Done (round 10).
                    nameFooter
                }
                if showsSuggestions {
                    suggestionsSection
                }
                PantryItemFields(
                    draft: $draft, name: nameIsSettled ? trimmedName : "", category: selectedIngredient?.category,
                    amountFocus: $isAmountFocused)
            }
            // The Note and its help text can scroll clear of the fade above the keyboard.
            .contentMargins(.bottom, DS.Size.formEndRoom, for: .scrollContent)
            // Snug to the bar, so the Amount field and the help under it show whole above Done
            // while the name is typed, on the Duo's short screen too (Hark's build 123 review,
            // round 10, item 5).
            .contentMargins(.top, DS.Space.xs, for: .scrollContent)
            .keyboardDismissal(showsDone: !PantrySheetLayout.isPad)
            .dsReadableForm()
            // Rows fade out under the sheet's bar instead of being cut by it, and the keyboard's
            // Done sits on a strip of its own, never on the field being typed in (build 122).
            .dsKeyboardBar(color: DS.Colors.groupedBackground)
            .dsSolidBarFade(color: DS.Colors.groupedBackground)
            .navigationTitle("Add to Pantry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .disabled(!canSave)
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            // The name comes first, so the sheet opens on it with the keyboard up (Hark's
            // review, build 122 round 4).
            .task {
                // Once the sheet is up, so the keyboard comes up with its Done row.
                try? await Task.sleep(for: Self.focusDelay)
                // A name that came filled in leaves the amount to type.
                if confirmedName != nil && confirmedName == trimmedName {
                    isAmountFocused = true
                } else {
                    isNameFocused = true
                }
            }
            .task(id: name) {
                let model =
                    suggestions
                    ?? IngredientSuggestions { [pantry] query in
                        try await pantry.searchCatalog(query)
                    }
                suggestions = model
                // A newer keystroke cancels this task while it waits.
                await model.update(for: showsSuggestions ? name : "")
            }
        }
        // A page-sized sheet on iPad, so the form's sections aren't cut off at a short sheet's
        // bottom edge (build 121).
        .presentationSizing(.page)
    }

    @ViewBuilder
    private var nameFooter: some View {
        if let existing = pantry.existingItem(named: trimmedName, ingredientID: selectedIngredient?.id) {
            Text("\(existing.displayName) is already in your pantry. Adding it again updates that item.")
        } else if let selectedIngredient {
            Text("A common ingredient, listed under \(PantryCategory.title(selectedIngredient.category)).")
        }
    }

    private var suggestionsSection: some View {
        Section {
            if let suggestions {
                ForEach(suggestions.results) { ingredient in
                    Button {
                        choose(ingredient)
                    } label: {
                        VStack(alignment: .leading, spacing: DS.Space.hairline) {
                            Text(ingredient.name)
                                .foregroundStyle(.primary)
                            Text(PantryCategory.title(ingredient.category))
                                .font(DS.Typography.subheadline)
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityHint("Adds this ingredient.")
                }
                if suggestions.isSearching && suggestions.results.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Searching…")
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let message = suggestions.errorMessage {
                    Text(message)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            let hasExactMatch =
                suggestions?.results.contains {
                    $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                } ?? false
            if !hasExactMatch {
                Button {
                    confirmedName = trimmedName
                    isNameFocused = false
                } label: {
                    DSIconRow(systemImage: "text.cursor") { Text("Add “\(trimmedName)” as Typed") }
                }
            }
        } header: {
            DSSectionHeader { Text("Suggestions") }
        }
    }

    private func choose(_ ingredient: CatalogIngredient) {
        chosen = ingredient
        name = ingredient.name
        isNameFocused = false
    }

    private func save() {
        Task {
            isSaving = true
            defer { isSaving = false }
            do {
                let item = try draft.newItem(name: trimmedName, ingredientID: selectedIngredient?.id)
                let added = try await pantry.add(item)
                onAdded?(added)
                dismiss()
            } catch is CancellationError {
                // Nothing to report.
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }
}

#Preview("Edit") {
    let session = HouseholdPreviewData.session()
    PantryEditSheet(item: PantryPreviewData.items[0])
        .environment(PantryPreviewData.store(session: session))
}

#Preview("Add") {
    let session = HouseholdPreviewData.session()
    PantryAddSheet()
        .environment(PantryPreviewData.store(session: session))
}
