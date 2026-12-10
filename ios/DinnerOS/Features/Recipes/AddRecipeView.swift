import SwiftUI

/// Where Add a Recipe starts: a blank form to write it, or reading a link or pasted text.
enum AddRecipeStart: Hashable {
    /// Write Your Own: the blank form.
    case write
    /// Import From a Website: a link, or the recipe's text pasted in.
    case importIt
}

/// Adding a recipe by hand on its own sheet: a link shared from Safari opens here, already
/// reading it. The Add a Recipe choices push `AddRecipeForm` instead.
struct AddRecipeView: View {
    /// A link shared from Safari: the screen opens on it and reads it right away.
    var initialLink: String? = nil
    var start: AddRecipeStart = .importIt
    /// Called with the saved recipe so the caller can dismiss and show it.
    var onSaved: (Recipe) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AddRecipeForm(start: start, initialLink: initialLink, title: "Add a Recipe", onSaved: onSaved) {
                dismiss()
            }
        }
    }
}

/// Adding a recipe by hand: write it, or paste text or a link, review what came back, save.
///
/// The review step is the point. Everything on it was read by a parser from
/// text nobody checked, so a person confirms it before it becomes one of the
/// household's recipes, and it stays the household's: a typed or pasted
/// recipe never enters the global catalog.
struct AddRecipeForm: View {
    let start: AddRecipeStart
    var initialLink: String? = nil
    let title: LocalizedStringKey
    var onSaved: (Recipe) -> Void = { _ in }
    /// Pushed from the Add a Recipe choices: Back goes to them, so there's no Cancel, and
    /// Write Your Own is already a choice, so there's no Type It Myself.
    var fromChooser = false
    /// Closes the whole sheet (Cancel, and after Save).
    let close: () -> Void

    @Environment(HouseholdStore.self) private var households
    @Environment(RecipeLibrary.self) private var library

    @State private var store: RecipeDraftStore?
    @State private var mode: EntryMode = .link
    /// For the iPhone Duo's cover screen, whose top bar is a column beside the page.
    @State private var safeArea = EdgeInsets()
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var text = ""
    @State private var link = ""

    private enum EntryMode: String, CaseIterable, Identifiable {
        case link
        case text

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .link: "Paste a Link"
            case .text: "Paste Text"
            }
        }
    }

    var body: some View {
        Group {
            if let store {
                content(store)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task {
            guard store == nil, let householdID = households.current?.household.id else { return }
            let store = library.makeDraftStore(householdID: householdID)
            self.store = store
            if start == .write {
                store.startBlank()
            } else if let initialLink {
                mode = .link
                link = initialLink
                await store.parse(url: initialLink)
            }
        }
    }

    @ViewBuilder
    private func content(_ store: RecipeDraftStore) -> some View {
        @Bindable var store = store
        switch store.step {
        case .entry, .parsing:
            entryForm(store)
        case .review, .saving:
            RecipeDraftReviewForm(store: store)
                .disabled(store.step == .saving)
                // On the Duo's cover screen the bar's buttons sit in a column beside the page and
                // only show at its top, so Save went out of reach once the form was scrolled
                // (build 124). A Save pinned under the form is always there, as Start Cooking is.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if verticalSizeClass == .regular, StartCookingPlacement.hasSideColumn(safeArea) {
                        Button("Save") { save(store) }
                            .buttonStyle(.dsPrimary(fullWidth: true))
                            .disabled(!store.canSave)
                            .padding(DS.Space.l)
                            .accessibilityIdentifier("DraftSaveBottom")
                            // In the form's own gray, with a fade above it: a white bar cut the
                            // last row (Add Ingredient) in half with a hard edge (Hark's build 136
                            // review, item 22). The form keeps the fade's height clear at its end,
                            // so its last row comes up whole above it.
                            .background(DS.Colors.groupedBackground)
                            .qaCover(.bar)
                            .dsEdgeFade(.top, color: DS.Colors.groupedBackground)
                            .padding(.top, DS.Size.edgeFade)
                    }
                }
                .onGeometryChange(for: EdgeInsets.self) {
                    $0.safeAreaInsets
                } action: {
                    safeArea = $0
                }
        }
    }

    private func save(_ store: RecipeDraftStore) {
        Task {
            if let recipe = await store.save() {
                onSaved(recipe)
                close()
            }
        }
    }

    @ViewBuilder
    private func entryForm(_ store: RecipeDraftStore) -> some View {
        Form {
            Section {
                Picker("How", selection: $mode) {
                    ForEach(EntryMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
            switch mode {
            case .text:
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 200)
                        .accessibilityLabel("Recipe text")
                } header: {
                    DSSectionHeader {
                        Text("Paste the Recipe")
                    }
                } footer: {
                    DSSectionFooter {
                        Text("Headings like \"Ingredients\" and \"Steps\" help us split it up. You’ll review it next.")
                    }
                }
            case .link:
                Section {
                    TextField("https://…", text: $link)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    // Paste reads the link right away: no Next to find after pasting.
                    DSPasteButton(accessibilityIdentifier: "ImportPasteLink") { strings in
                        guard let first = strings.first else { return }
                        link = RecipePageLoader.link(in: first)
                        Keyboard.dismiss()
                        Task { await store.parse(url: link) }
                    }
                    .fixedSize()
                } header: {
                    Text("Paste a Link")
                } footer: {
                    DSSectionFooter {
                        Text(
                            "Any recipe site works. We save the ingredients and a link back to the page, and you check them before saving."
                        )
                    }
                }
            }
            if let message = store.errorMessage {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .accessibilityIdentifier("ImportError")
                }
            }
            // A link that couldn't be read is never a dead end: write it in with the link kept,
            // or paste the recipe's text.
            if store.failedLink != nil, mode == .link {
                Section {
                    Button("Write Your Own") {
                        store.writeOwnKeepingLink()
                    }
                    .accessibilityIdentifier("ImportFailedWriteOwn")
                    Button("Paste Text") {
                        mode = .text
                    }
                    .accessibilityIdentifier("ImportFailedPasteText")
                } footer: {
                    DSSectionFooter {
                        Text("Type the recipe in and we’ll keep the link with it, or paste the recipe’s text.")
                    }
                }
            } else if !fromChooser {
                Section {
                    Button("Type It Myself") {
                        store.startBlank()
                    }
                }
            }
        }
        .overlay {
            if store.step == .parsing {
                ProgressView("Reading…")
                    .padding(DS.Space.l)
                    .background(.regularMaterial, in: .rect(cornerRadius: DS.Radius.medium))
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !fromChooser {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { close() }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            if let store {
                switch store.step {
                case .entry, .parsing:
                    Button("Next") {
                        // Out of the way of the progress and, if it fails, what to do next.
                        Keyboard.dismiss()
                        Task {
                            switch mode {
                            case .text: await store.parse(text: text)
                            case .link: await store.parse(url: link)
                            }
                        }
                    }
                    .disabled(store.isBusy || currentInput.isEmpty)
                case .review, .saving:
                    Button("Save") { save(store) }
                        .disabled(!store.canSave)
                }
            }
        }
    }

    private var currentInput: String {
        let value = mode == .text ? text : link
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The review step: every field the parser filled, editable. The photo comes first, then the
/// name, the servings and times, the ingredients one sheet at a time, and the steps.
struct RecipeDraftReviewForm: View {
    @Bindable var store: RecipeDraftStore

    @Environment(RecipeLibrary.self) private var library
    @State private var photo = RecipePhotoModel()
    @State private var ingredientSheet: IngredientSheetTarget<UUID>?
    /// Type Several: ingredient lines typed one per line, while its sheet is open.
    @State private var isTypingSeveral = false
    @State private var reorder: ReorderTarget?
    @State private var openTime: TimeField?
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name
        case headline
        case step(Int)
    }

    private enum TimeField {
        case prep
        case cook
    }

    private var warnings: [String] { store.draft.listedWarnings }

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onChange(of: focus) { _, field in
                    if case .step(let index) = field {
                        withAnimation { proxy.scrollTo(StepRowID(index: index), anchor: .center) }
                    }
                }
        }
        .keyboardDismissal()
        .recipePhotoPickers(
            photo, imageURL: $store.draft.imageURL, searchText: store.draft.name,
            source: RecipePhotoSource(upload: { try await store.uploadPhoto($0) })
        )
        .dsSheet(item: $ingredientSheet) { target in
            ingredientEditor(target)
        }
        .dsSheet(item: $reorder) { target in
            reorderSheet(target)
        }
        .dsSheet(isPresented: $isTypingSeveral) {
            IngredientLinesSheet { text in await store.addIngredientLines(text) }
        }
        .task { await library.loadIngredientNames() }
    }

    private var form: some View {
        Form {
            if store.draft.fromURL {
                Section {
                    Label(ImportedRecipeText.note, systemImage: "checklist")
                        .font(.subheadline)
                    if let link = store.draft.sourceURL, let url = URL(string: link) {
                        Link(destination: url) {
                            Label("View Recipe", systemImage: "safari")
                        }
                    }
                }
            }
            if !store.draft.fromURL, let link = store.draft.sourceURL, let url = URL(string: link) {
                // Written in after a link couldn't be read: the link is saved with it.
                Section {
                    Link(destination: url) {
                        Label("View Recipe", systemImage: "safari")
                    }
                    .accessibilityIdentifier("DraftSourceLink")
                    .accessibilityValue(link)
                    Button("Remove Link", role: .destructive) {
                        store.draft.sourceURL = nil
                    }
                } footer: {
                    DSSectionFooter {
                        Text("We’ll save this link with your recipe.")
                    }
                }
            }
            if !warnings.isEmpty {
                Section {
                    ForEach(warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                    }
                } header: {
                    DSSectionHeader {
                        Text("Check These")
                    }
                }
            }
            RecipePhotoSection(model: photo, imageURL: $store.draft.imageURL)
            Section {
                TextField("Recipe Name", text: $store.draft.name)
                    .font(.title3.weight(.semibold))
                    .textInputAutocapitalization(.words)
                    .submitLabel(store.draft.fromURL ? .done : .next)
                    .focused($focus, equals: .name)
                    .onSubmit { if !store.draft.fromURL { focus = .headline } }
                    .frame(minHeight: DS.Size.tapTarget)
                if !store.draft.fromURL {
                    TextField(
                        "Short description (optional)", text: Binding($store.draft.headline, replacingNilWith: ""),
                        axis: .vertical
                    )
                    .lineLimit(1...4)
                    .focused($focus, equals: .headline)
                    .frame(minHeight: DS.Size.tapTarget)
                }
            } header: {
                DSSectionHeader { Text("Recipe") }
            }
            detailsSection
            ingredientsSection
            if !store.draft.fromURL {
                stepsSection
            }
            NutritionSection(values: $store.draft.nutrition)
        }
    }

    // MARK: Servings and times

    private var detailsSection: some View {
        Section {
            RecipeServingsField(servings: $store.draft.servings)
            if !store.draft.fromURL {
                RecipeTimeField(title: "Prep time", minutes: $store.draft.prepTime, isOpen: isOpen(.prep))
                RecipeTimeField(title: "Cook time", minutes: $store.draft.cookTime, isOpen: isOpen(.cook))
            }
            RecipeCuisineField(values: store.draft.cuisines, options: library.cuisineOptions) {
                store.pickCuisines($0)
            }
            .task { await library.loadCuisineOptions() }
            .task(id: store.draft.name) {
                // Wait for a pause in typing before asking what the title names.
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                await store.guessCuisine(using: library.guessCuisine)
            }
        } header: {
            DSSectionHeader {
                Text("Details")
            }
        } footer: {
            DSSectionFooter {
                if !store.draft.fromURL, store.draft.totalTime > 0 {
                    Text("Total: \(RecipeFormat.minutes(store.draft.totalTime))")
                }
            }
        }
    }

    /// Only one time picker open at a time.
    private func isOpen(_ field: TimeField) -> Binding<Bool> {
        Binding(
            get: { openTime == field },
            set: { open in
                Keyboard.dismiss()
                openTime = open ? field : nil
            })
    }

    // MARK: Ingredients

    private var ingredientsSection: some View {
        Section {
            let lines = store.draft.ingredients
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    if let group = line.group, !group.isEmpty, startsGroup(at: index) {
                        Text(group)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DS.Colors.secondaryText)
                            .padding(.top, DS.Space.xxs)
                    }
                    RecipeListRow(
                        title: line.name,
                        detail: IngredientFields.detail(
                            quantity: line.quantity ?? "", unit: line.unit ?? "count", note: line.note ?? ""),
                        caption: originalLine(line),
                        canMoveUp: index > 0, canMoveDown: index < lines.count - 1,
                        onEdit: { ingredientSheet = .edit(line.id) },
                        onMove: { store.draft.ingredients.move(at: index, by: $0) },
                        onDelete: { store.draft.ingredients.removeAll { $0.id == line.id } })
                }
            }
            Button {
                Keyboard.dismiss()
                ingredientSheet = .new
            } label: {
                Label("Add Ingredient", systemImage: "plus")
                    .frame(minHeight: DS.Size.tapTarget)
            }
            // The fast way for a recipe typed from a card or a note: every line at once.
            Button {
                Keyboard.dismiss()
                isTypingSeveral = true
            } label: {
                Label("Type Several", systemImage: "text.badge.plus")
                    .frame(minHeight: DS.Size.tapTarget)
            }
        } header: {
            SectionHeaderWithMenu(title: "Ingredients") {
                Button("Reorder & Delete Ingredients", systemImage: "arrow.up.arrow.down") {
                    reorder = .ingredients
                }
                .disabled(store.draft.ingredients.isEmpty)
            }
        }
    }

    private func originalLine(_ line: RecipeDraftIngredient) -> String? {
        guard let raw = line.rawText, !raw.isEmpty, raw != line.name else { return nil }
        return String(localized: "Original line: \(raw)")
    }

    @ViewBuilder
    private func ingredientEditor(_ target: IngredientSheetTarget<UUID>) -> some View {
        switch target {
        case .new:
            IngredientEditorSheet(mode: .new, units: RecipeUnit.codes, names: library.ingredientNames) { fields in
                store.draft.ingredients.append(RecipeDraftIngredient(fields: fields))
            }
        case .edit(let id):
            if let line = store.draft.ingredients.first(where: { $0.id == id }) {
                IngredientEditorSheet(
                    mode: .edit, initial: line.fields, units: units(for: line.unit ?? "count"),
                    names: library.ingredientNames
                ) { fields in
                    guard let i = store.draft.ingredients.firstIndex(where: { $0.id == id }) else { return }
                    store.draft.ingredients[i].apply(fields)
                }
            }
        }
    }

    // MARK: Steps

    private var stepsSection: some View {
        Section {
            ForEach(store.draft.steps.indices, id: \.self) { index in
                StepEntryRow(
                    index: index, text: $store.draft.steps[index], count: store.draft.steps.count,
                    focus: $focus, field: .step(index),
                    onMove: { store.draft.steps.move(at: index, by: $0) },
                    onDelete: { store.draft.steps.remove(at: index) }
                )
                .id(StepRowID(index: index))
            }
            Button {
                store.draft.steps.append("")
                let index = store.draft.steps.count - 1
                DispatchQueue.main.async { focus = .step(index) }
            } label: {
                Label("Add Step", systemImage: "plus")
                    .frame(minHeight: DS.Size.tapTarget)
            }
        } header: {
            SectionHeaderWithMenu(title: "Steps") {
                Button("Reorder & Delete Steps", systemImage: "arrow.up.arrow.down") {
                    reorder = .steps
                }
                .disabled(store.draft.steps.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func reorderSheet(_ target: ReorderTarget) -> some View {
        switch target {
        case .ingredients:
            ReorderDeleteSheet(
                title: "Reorder & Delete Ingredients",
                items: store.draft.ingredients.enumerated().map { index, line in
                    ReorderItem(
                        id: index, title: line.name,
                        detail: IngredientFields.detail(
                            quantity: line.quantity ?? "", unit: line.unit ?? "count", note: line.note ?? ""))
                }
            ) { places in
                store.draft.ingredients = store.draft.ingredients.reordered(by: places)
            }
        case .steps:
            ReorderDeleteSheet(
                title: "Reorder & Delete Steps",
                items: store.draft.steps.enumerated().map { index, step in
                    ReorderItem(id: index, title: String(localized: "Step \(index + 1)"), detail: step)
                }
            ) { places in
                store.draft.steps = store.draft.steps.reordered(by: places)
            }
        }
    }

    /// Whether the line at `index` is the first under its heading.
    private func startsGroup(at index: Int) -> Bool {
        let lines = store.draft.ingredients
        return index == 0 || lines[index - 1].group != lines[index].group
    }

    private func units(for unit: String) -> [String] {
        RecipeUnit.codes.contains(unit) ? RecipeUnit.codes : [unit] + RecipeUnit.codes
    }
}

/// Type Several: a box for ingredient lines, one per line, added all at once.
struct IngredientLinesSheet: View {
    /// Adds the lines and returns how many were added.
    let add: (String) async -> Int

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isAdding = false
    @FocusState private var focused: Bool

    private var lineCount: Int { IngredientLines.lines(in: text).count }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 180)
                        .focused($focused)
                        .accessibilityLabel("Ingredients, one per line")
                        .accessibilityIdentifier("IngredientLines")
                } footer: {
                    DSSectionFooter {
                        Text("One per line, like “2 Tbsp garlic, minced”. You can check each one after.")
                    }
                }
            }
            .dsReadableForm()
            .navigationTitle("Type Several")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(lineCount > 1 ? "Add \(lineCount)" : "Add") {
                        isAdding = true
                        Task {
                            _ = await add(text)
                            isAdding = false
                            dismiss()
                        }
                    }
                    .disabled(lineCount == 0 || isAdding)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Which ingredient sheet is open: a new one, or one being edited.
enum IngredientSheetTarget<ID: Hashable>: Identifiable, Hashable {
    case new
    case edit(ID)

    var id: Self { self }
}

/// Which list Reorder & Delete is showing.
enum ReorderTarget: Identifiable {
    case ingredients
    case steps

    var id: Self { self }
}

struct StepRowID: Hashable {
    let index: Int
}

extension RecipeDraftIngredient {
    init(fields: IngredientFields) {
        self.init()
        apply(fields)
    }

    /// The line as the New Ingredient sheet shows it.
    var fields: IngredientFields {
        IngredientFields(quantity: quantity ?? "", unit: unit ?? "count", name: name, note: note ?? "")
    }

    /// Saves what the sheet changed. The original line from the page stays for reference.
    mutating func apply(_ fields: IngredientFields) {
        name = fields.name
        quantity = fields.quantity.isEmpty ? nil : fields.quantity
        unit = fields.unit
        note = fields.note.isEmpty ? nil : fields.note
    }
}

/// A section title with a menu of list actions on the right, like Reorder & Delete.
struct SectionHeaderWithMenu<Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Menu {
                actions()
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 44, height: 32)
                    .contentShape(.rect)
            }
            .accessibilityLabel("\(Text(title)) Options")
        }
    }
}

/// One step: its number, the text typed right in the row, and a menu to move or delete it.
struct StepEntryRow<Field: Hashable>: View {
    let index: Int
    @Binding var text: String
    let count: Int
    var focus: FocusState<Field?>.Binding
    let field: Field
    let onMove: (Int) -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.sm) {
            Text("\(index + 1)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(DS.Colors.secondaryText)
                .frame(minWidth: 22, minHeight: 32, alignment: .leading)
                .accessibilityHidden(true)
            TextField("What to do", text: $text, axis: .vertical)
                .lineLimit(2...12)
                .focused(focus, equals: field)
                .padding(.vertical, DS.Space.xs)
                .accessibilityLabel("Step \(index + 1)")
            Menu {
                Button("Edit", systemImage: "pencil") { focus.wrappedValue = field }
                Button("Move Up", systemImage: "arrow.up") { onMove(-1) }
                    .disabled(index == 0)
                Button("Move Down", systemImage: "arrow.down") { onMove(1) }
                    .disabled(index >= count - 1)
                Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DS.Colors.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More for step \(index + 1)")
        }
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}

/// A binding that shows `replacement` where the value is `nil`, and writes
/// `nil` back when the field is emptied, so an untouched optional stays absent.
extension Binding {
    init(_ source: Binding<String?>, replacingNilWith replacement: String) where Value == String {
        self.init(
            get: { source.wrappedValue ?? replacement },
            set: { source.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    init(_ source: Binding<Int?>, replacingNilWith replacement: Int) where Value == Int {
        self.init(
            get: { source.wrappedValue ?? replacement },
            set: { source.wrappedValue = $0 == 0 ? nil : $0 })
    }
}
