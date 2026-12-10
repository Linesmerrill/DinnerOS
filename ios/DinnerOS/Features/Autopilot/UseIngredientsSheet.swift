import SwiftUI

/// "Pick Ingredients to Use Up": pantry items Autopilot should cook with this week. Only what's
/// in stock and not past its date can be picked (`PantryItem.canBeUsedUp`). Picks show as chips
/// at the top; Done saves them and suggests the week again. The pantry comes from the saved
/// answer when offline, so picking still works; saving needs a connection, and a failed save
/// keeps the picks here.
struct UseIngredientsSheet: View {
    let week: ISOWeek

    @Environment(AutopilotStore.self) private var autopilot
    @Environment(PantryStore.self) private var pantry
    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss

    @State private var selection = UseIngredientsSelection()
    /// Set once the member picks or removes something, so a late load doesn't undo it.
    @State private var hasEdited = false
    @State private var isSaving = false
    /// The picks were saved but the week wasn't suggested again (offline): Done tries again.
    @State private var needsSuggestions = false
    @State private var failure: String?
    /// The name Add to Pantry opens with.
    @State private var adding: AddingItem?
    /// The search is active; ended after Add to Pantry so Done shows again.
    @State private var isSearching = false

    private struct AddingItem: Identifiable {
        let name: String
        var id: String { name }
    }

    private var saved: AutopilotUseIngredients { autopilot.useIngredients(for: week) }
    private var chips: [UseIngredientsSelection.Chip] { selection.chips(in: pantry.items) }
    private var results: [PantryItem] { selection.results(in: pantry.items) }
    private var noResultsQuery: String? { selection.noResultsQuery(in: pantry.items) }

    var body: some View {
        NavigationStack {
            list
                .navigationTitle("Use Up")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $selection.search, isPresented: $isSearching,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search your pantry"
                )
                .autocorrectionDisabled()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .accessibilityIdentifier("UseIngredients.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isSaving {
                            ProgressView()
                                .accessibilityLabel("Saving")
                        } else {
                            Button("Done") { save() }
                                .accessibilityIdentifier("UseIngredients.done")
                        }
                    }
                }
                .disabled(isSaving)
                .dsSheet(item: $adding) { item in
                    PantryAddSheet(initialName: item.name) { added in
                        if added.canBeUsedUp() {
                            selection.select(added)
                            hasEdited = true
                        }
                        selection.search = ""
                        isSearching = false
                    }
                }
        }
        .interactiveDismissDisabled(isSaving)
        .presentationSizing(.page)
        .task { await start() }
        .alert(
            "Couldn’t Update Suggestions",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var list: some View {
        List {
            if !chips.isEmpty {
                Section {
                    ChipFlowLayout(spacing: DS.Space.s) {
                        ForEach(chips) { chip in
                            RemovableChip(title: chip.name) {
                                selection.remove(chip.id)
                                hasEdited = true
                            }
                        }
                    }
                    .padding(.vertical, DS.Space.xxs)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("UseIngredients.chips")
                } header: {
                    DSSectionHeader {
                        Text("Using Up")
                    }
                } footer: {
                    DSSectionFooter {
                        Text("Suggestions will use these first.")
                    }
                }
            }
            pantrySection
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private var pantrySection: some View {
        if pantry.items.isEmpty, pantry.phase == .loading || pantry.phase == .idle {
            Section {
                HStack(spacing: DS.Space.s) {
                    ProgressView()
                    Text("Loading your pantry…")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .accessibilityElement(children: .combine)
            }
        } else if pantry.items.isEmpty, case .failed(let message) = pantry.phase {
            Section {
                FormErrorLabel(message: message)
                Button("Try Again") {
                    Task { await pantry.retry() }
                }
            }
        } else if let query = noResultsQuery {
            Section {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    Text("No results for “\(query)”")
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("UseIngredients.noResults")
                    Button {
                        adding = AddingItem(name: query)
                    } label: {
                        Label("Add to Pantry", systemImage: "plus")
                    }
                    .buttonStyle(.dsSecondary(.small))
                    .accessibilityIdentifier("UseIngredients.addToPantry")
                }
                .padding(.vertical, DS.Space.xxs)
            }
        } else if results.isEmpty {
            Section {
                Text("Nothing in your pantry is in stock. Search to add something.")
                    .foregroundStyle(DS.Colors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Section {
                ForEach(results) { item in
                    row(item)
                }
            } header: {
                DSSectionHeader {
                    Text("In Your Pantry")
                }
            } footer: {
                DSSectionFooter {
                    if selection.isFull {
                        Text("You can pick up to \(selection.maxCount).")
                    }
                }
            }
        }
    }

    private func row(_ item: PantryItem) -> some View {
        let isSelected = selection.isSelected(item.id)
        let isDisabled = !isSelected && selection.isFull
        return Button {
            selection.toggle(item)
            hasEdited = true
        } label: {
            HStack(spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    Text(item.displayName)
                        .foregroundStyle(isDisabled ? DS.Colors.disabledText : Color.primary)
                    if let amount = PantryFormat.amount(item) {
                        Text(amount)
                            .font(.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                }
                Spacer(minLength: DS.Space.s)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : DS.Colors.secondaryText)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("UseIngredients.row.\(item.displayName)")
    }

    private func start() async {
        if !hasEdited { selection = carryingSearch(UseIngredientsSelection(saved: saved)) }
        if let householdID = households.current?.household.id {
            async let loadPantry: Void = pantry.activate(householdID: householdID)
            async let loadPicks: Void = autopilot.loadUseIngredients(week: week)
            _ = await (loadPantry, loadPicks)
        }
        if !hasEdited { selection = carryingSearch(UseIngredientsSelection(saved: saved)) }
    }

    /// A fresh selection that keeps what's typed in the search field.
    private func carryingSearch(_ fresh: UseIngredientsSelection) -> UseIngredientsSelection {
        var fresh = fresh
        fresh.search = selection.search
        return fresh
    }

    /// Saves the picks and suggests the week again. Nothing changed: just closes.
    private func save() {
        guard selection.differs(from: saved) || needsSuggestions else {
            dismiss()
            return
        }
        let ids = selection.selectedIDs
        isSaving = true
        needsSuggestions = true
        Task {
            defer { isSaving = false }
            do {
                try await autopilot.useIngredientsAndSuggest(ids, week: week)
                needsSuggestions = false
                dismiss()
            } catch is CancellationError {
                // Planning needs Plus: its purchase screen is showing.
                dismiss()
            } catch {
                failure = HouseholdStore.message(for: error)
            }
        }
    }
}

/// A picked ingredient at the top of the sheet; tapping it takes it off.
private struct RemovableChip: View {
    let title: String
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            HStack(spacing: DS.Space.xxs) {
                Text(title)
                    .lineLimit(2)
                Image(systemName: "xmark")
                    .imageScale(.small)
                    .fontWeight(.semibold)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)
            .padding(.horizontal, DS.Space.sm)
            .padding(.vertical, DS.Space.xs)
            .foregroundStyle(DS.Colors.onAccent)
            .background(Color.accentColor, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Remove \(title)"))
        .accessibilityIdentifier("UseIngredients.chip.\(title)")
    }
}
