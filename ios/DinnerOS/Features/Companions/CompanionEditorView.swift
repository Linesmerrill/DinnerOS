import SwiftUI

/// Quick setup for a companion: a name, then everything else optional. Pushed in the
/// Companions list's stack, and opened as a sheet from Add a Recipe ("Add a Companion").
///
/// With unsaved edits it never closes on a swipe: the sheet can't be swiped down, and pushed,
/// Back becomes Cancel, which asks first (Merrill, Dec 6: swiping down from the Recipes picker
/// closed the whole form and lost what he'd typed). The Recipes picker pushes inside the same
/// stack, so Back returns here with the draft kept.
struct CompanionEditorView: View {
    /// How it's shown: in its own sheet, or pushed onto the caller's navigation stack.
    enum Presentation {
        case sheet
        case pushed
    }

    let householdID: String
    private let existing: Companion?
    private let onSaved: (Companion) -> Void
    private let presentation: Presentation

    @Environment(CompanionsStore.self) private var companions: CompanionsStore?
    @Environment(AutopilotStore.self) private var autopilot: AutopilotStore?
    @Environment(\.dismiss) private var dismiss

    @State private var draft: CompanionDraft
    /// The draft as it opened, so it knows when there's something to lose.
    private let initialDraft: CompanionDraft
    @State private var confirmsDiscard = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var confirmsDelete = false

    /// A new companion.
    init(householdID: String, presentation: Presentation = .sheet, onSaved: @escaping (Companion) -> Void) {
        self.householdID = householdID
        existing = nil
        self.onSaved = onSaved
        self.presentation = presentation
        initialDraft = CompanionDraft()
        _draft = State(initialValue: initialDraft)
    }

    /// A new companion, for a caller that only needs to know it was saved.
    init(householdID: String, presentation: Presentation = .sheet, onSaved: @escaping () -> Void) {
        self.init(householdID: householdID, presentation: presentation, onSaved: { (_: Companion) in onSaved() })
    }

    /// Changes a saved companion.
    init(
        householdID: String, companion: Companion, presentation: Presentation = .sheet,
        onSaved: @escaping (Companion) -> Void = { _ in }
    ) {
        self.householdID = householdID
        existing = companion
        self.onSaved = onSaved
        self.presentation = presentation
        initialDraft = CompanionDraft(companion)
        _draft = State(initialValue: initialDraft)
    }

    private var hasEdits: Bool { draft.hasEdits(from: initialDraft) }

    private var frequencies: [CompanionOption] { companions?.frequencies ?? CompanionOption.fallbackFrequencies }
    private var modes: [CompanionOption] { companions?.modes ?? CompanionOption.fallbackModes }

    private var cuisineOptions: [AutopilotOption] {
        let options = autopilot?.vocabulary?.cuisines ?? []
        return options.isEmpty ? CompanionCuisines.fallback : options
    }

    var body: some View {
        switch presentation {
        case .sheet:
            NavigationStack { form }
        case .pushed:
            form
                // Back, or the edge swipe, would lose the edits: Cancel asks first instead.
                .navigationBarBackButtonHidden(hasEdits)
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name, prompt: Text("Tortilla chips"))
                    .textInputAutocapitalization(.sentences)
                    .accessibilityIdentifier("CompanionName")
            } header: {
                DSSectionHeader {
                    Text("Name")
                }
            } footer: {
                DSSectionFooter {
                    if let recipe = draft.linkedRecipe {
                        Text("Made from your \(recipe.name) recipe. Adding it plans that recipe with the meal.")
                    }
                }
            }
            if draft.linkedRecipe == nil {
                storeSection
            }
            goesWithSection
            Section {
                Picker("How Often", selection: $draft.frequency) {
                    ForEach(frequencies) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                DSSectionHeader {
                    Text("How Often")
                }
            } footer: {
                DSSectionFooter {
                    if draft.frequency == Companion.onlyWithMeals, !draft.goesWithSomething {
                        Text("Pick what it goes with, or how often you buy it.")
                    }
                }
            }
            Section {
                Picker("When It’s Due", selection: $draft.mode) {
                    ForEach(modes) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                DSSectionHeader { Text("When It’s Due") }
            }
            if let errorMessage {
                Section {
                    FormErrorLabel(message: errorMessage)
                }
            }
            if existing != nil {
                Section {
                    Button("Delete Companion", role: .destructive) {
                        confirmsDelete = true
                    }
                    .accessibilityIdentifier("CompanionDelete")
                }
            }
        }
        .dsReadableForm()
        .navigationTitle(existing == nil ? "New Companion" : "Edit Companion")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if presentation == .sheet || hasEdits {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }
                        .accessibilityIdentifier("CompanionCancel")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") { save() }
                        .disabled(!draft.canSave)
                        .accessibilityIdentifier("CompanionSave")
                }
            }
        }
        .confirmationDialog(
            "Delete \(draft.name)?", isPresented: $confirmsDelete, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if draft.linkedRecipe != nil {
                Text("Your recipe stays. It just won’t be suggested as a companion.")
            }
        }
        // The bar's Save scrolls out of reach on the Duo's cover screen (build 124).
        .dsCoverScreenConfirm(
            "Save", isBusy: isSaving, isEnabled: draft.canSave, identifier: CoverScreenConfirmID.save
        ) { save() }
        .confirmationDialog("Discard your changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .interactiveDismissDisabled(isSaving || hasEdits)
        .task {
            if autopilot?.vocabulary == nil {
                await autopilot?.activate(householdID: householdID)
            }
            if companions?.householdID != householdID {
                await companions?.load(householdID: householdID)
            }
        }
    }

    private func cancel() {
        if hasEdits {
            confirmsDiscard = true
        } else {
            dismiss()
        }
    }

    private var storeSection: some View {
        Section {
            TextField("What to Buy", text: $draft.storeItem, prompt: Text("Same as the name"))
                .textInputAutocapitalization(.sentences)
                .accessibilityIdentifier("CompanionStoreItem")
            Stepper(value: $draft.quantity, in: 0...99) {
                if draft.quantity == 0 {
                    Text("How Many: Any")
                } else {
                    Text("How Many: \(draft.quantity)")
                }
            }
            TextField("Product Link", text: $draft.productLink, prompt: Text("Paste a link to the product"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            DSSectionHeader {
                Text("At the Store")
            }
        } footer: {
            DSSectionFooter {
                Text("All optional. It goes on the list under its name unless you say what to buy.")
            }
        }
    }

    private var goesWithSection: some View {
        Section {
            ValueChipGroup(
                options: cuisineOptions, selection: $draft.cuisines, maxCount: 12, initialCount: 60)
            NavigationLink {
                CompanionRecipePicker(selection: $draft.recipes)
            } label: {
                LabeledContent("Recipes", value: recipesSummary)
            }
            .accessibilityIdentifier("CompanionRecipes")
        } header: {
            DSSectionHeader {
                Text("Goes With")
            }
        } footer: {
            DSSectionFooter {
                Text("Pick cuisines or recipes. It’s suggested when one of them is on the menu.")
            }
        }
    }

    private var recipesSummary: String {
        switch draft.recipes.count {
        case 0: String(localized: "None")
        case 1: draft.recipes[0].name
        default: String(localized: "\(draft.recipes.count) recipes")
        }
    }

    private func save() {
        guard let companions, draft.canSave else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                let saved = try await companions.save(draft, id: existing?.id, householdID: householdID)
                onSaved(saved)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }

    private func delete() {
        guard let companions, let existing else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await companions.delete(id: existing.id, householdID: householdID)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }
}

/// Cuisines to offer before the Autopilot vocabulary loads, or from an older server.
enum CompanionCuisines {
    static let fallback: [AutopilotOption] = [
        ("american", "American"), ("chinese", "Chinese"), ("french", "French"), ("greek", "Greek"),
        ("indian", "Indian"), ("italian", "Italian"), ("japanese", "Japanese"), ("korean", "Korean"),
        ("mediterranean", "Mediterranean"), ("mexican", "Mexican"), ("middle eastern", "Middle Eastern"),
        ("thai", "Thai"), ("vietnamese", "Vietnamese"),
    ].map {
        AutopilotOption(
            value: $0.0, label: String(localized: String.LocalizationValue($0.1)), description: nil, recipeCount: nil)
    }
}

/// Picks the main meals a companion goes with, over its own copy of the library so the
/// Menu's search doesn't change.
struct CompanionRecipePicker: View {
    @Binding var selection: [CompanionRecipe]

    @Environment(RecipeLibrary.self) private var library
    @Environment(HouseholdStore.self) private var households

    @State private var picker: RecipeLibrary?
    @State private var searchText = ""
    /// `searchText` once typing pauses; what the list is filtered by.
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            DSSearchField("Search recipes", text: $searchText)
            if let picker {
                content(picker)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Recipes")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let householdID = households.current?.household.id else { return }
            let picker = picker ?? library.makeIndependentCopy()
            self.picker = picker
            await picker.activate(householdID: householdID)
        }
        .task(id: searchText) {
            guard searchText != search else { return }
            do {
                try await Task.sleep(for: DS.searchDebounce)
            } catch {
                return
            }
            search = searchText
            await picker?.loadAll()
        }
    }

    @ViewBuilder
    private func content(_ picker: RecipeLibrary) -> some View {
        let meals = picker.search(search).filter { !$0.isAddon }
        List {
            ForEach(meals) { summary in
                let isSelected = selection.contains { $0.id == summary.id }
                Button {
                    var draft = CompanionDraft()
                    draft.recipes = selection
                    draft.toggleRecipe(CompanionRecipe(id: summary.id, name: summary.name))
                    selection = draft.recipes
                } label: {
                    HStack {
                        CompactRecipeRow(summary: summary)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if picker.hasMore, search.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .task(id: picker.nextCursor) {
                        await picker.loadMore()
                    }
            }
        }
        .overlay {
            if meals.isEmpty, !search.isEmpty, picker.phase == .loaded {
                ContentUnavailableView.search(text: search)
            } else if meals.isEmpty, !picker.hasMore, picker.phase == .loaded {
                ContentUnavailableView(
                    "No Recipes", systemImage: "fork.knife", description: Text("Add a recipe first."))
            }
        }
    }
}

#Preview("New") {
    let session = HouseholdPreviewData.session()
    CompanionEditorView(householdID: "household-preview", onSaved: { (_: Companion) in })
        .environment(CompanionsStore.preview(session: session))
        .environment(AutopilotPreviewData.store(session: session))
        .environment(HouseholdPreviewData.store(session: session))
        .environment(RecipePreviewData.library(session: session))
}
