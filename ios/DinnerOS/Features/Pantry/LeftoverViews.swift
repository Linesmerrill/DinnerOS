import SwiftUI

// Keep leftovers or not (Merrill, build 124): what happens to what's left of an ingredient,
// set from Shop, putting the groceries away, marking a meal made, the pantry item, and
// Household > Leftovers. The server decides every item's choice; these views show it and
// change it through `LeftoversStore`, which keeps a change made offline until it's sent.

// MARK: - Shop

enum LeftoverMenu {
    /// The "Leftovers" row of a Shop line's menu: the three choices, the one in effect checked.
    static func item(for name: String, store: LeftoversStore) -> DSMenuItem {
        let current = store.choice(for: name)
        return DSMenuItem.submenu(
            String(localized: "Leftovers"), systemImage: "takeoutbag.and.cup.and.straw", group: "",
            items: LeftoverChoice.allCases.map { choice in
                DSMenuItem(
                    title: choice.title, systemImage: choice.systemImage, isChecked: choice == current,
                    identity: "leftovers|\(choice.rawValue)"
                ) {
                    Task { await store.setChoice(choice, for: name) }
                }
            })
    }
}

extension LeftoverMenu {
    /// A Shop line's menu with its Leftovers row. With "Always Have It" there, the two share one
    /// "Pantry" row: a line in two meals ran past the bottom of a small iPhone and the iPhone
    /// Duo's cover screen with Leftovers as a group of its own (build 124). Otherwise Leftovers
    /// joins the "Already Have It" group, or ends the menu when there's none.
    static func joined(_ items: [DSMenuItem], leftovers: DSMenuItem) -> [DSMenuItem] {
        var items = items
        if let always = items.firstIndex(where: { $0.id == ShopRemoveOptions.alwaysHaveIdentity }) {
            var alwaysRow = items[always]
            alwaysRow.group = nil
            var choices = leftovers.submenu
            if !choices.isEmpty { choices[0].group = leftovers.title }
            items[always] = DSMenuItem.submenu(
                String(localized: "Pantry"), systemImage: "cabinet", group: items[always].group,
                items: [alwaysRow] + choices)
            return items
        }
        var row = leftovers
        if let have = items.lastIndex(where: { $0.group == String(localized: "Already Have It") }) {
            row.group = nil
            items.insert(row, at: have + 1)
        } else {
            items.append(row)
        }
        return items
    }
}

// MARK: - Pantry item

/// The pantry item's "Leftovers" choice. A change is saved at once, apart from Save.
struct PantryLeftoversSection: View {
    let name: String

    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?
    @Environment(HouseholdStore.self) private var households

    var body: some View {
        if let leftovers {
            Section {
                Picker(
                    "Leftovers",
                    selection: Binding(
                        get: { leftovers.choice(for: name) },
                        set: { choice in Task { await leftovers.setChoice(choice, for: name) } })
                ) {
                    ForEach(LeftoverChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .accessibilityIdentifier("pantry.leftovers")
            } footer: {
                DSSectionFooter {
                    Text(Self.footer(leftovers.choice(for: name)))
                }
            }
            .task {
                if let id = households.current?.household.id, leftovers.householdID != id || leftovers.overview == nil {
                    await leftovers.load(householdID: id)
                }
            }
        }
    }

    static func footer(_ choice: LeftoverChoice) -> String {
        switch choice {
        case .keep: String(localized: "What’s left after cooking stays in the pantry.")
        case .ask: String(localized: "We’ll ask what to do with what’s left.")
        case .dontKeep: String(localized: "What’s left is tossed, so the list always buys it.")
        }
    }
}

// MARK: - Household

/// Household > Leftovers: the choice for every item, and the household's own choices.
struct LeftoverSettingsView: View {
    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?
    @Environment(HouseholdStore.self) private var households

    private var canEdit: Bool { households.access?.can(.pantryEdit) == true }

    var body: some View {
        Form {
            if let leftovers {
                if let message = leftovers.errorMessage {
                    Section { FormErrorLabel(message: message) }
                }
                Section {
                    Picker(
                        "Every item",
                        selection: Binding(
                            get: { leftovers.defaultChoice },
                            set: { choice in Task { await leftovers.setDefault(choice) } })
                    ) {
                        ForEach(LeftoverChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .disabled(!canEdit)
                    .accessibilityIdentifier("leftovers.default")
                } footer: {
                    DSSectionFooter {
                        Text("Keep in Pantry still asks about cans and things you only use once.")
                    }
                }
                Section {
                    if leftovers.choices.isEmpty {
                        Text("No items yet. Set one from Shop, the pantry, or when you mark a meal made.")
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    ForEach(leftovers.choices) { record in
                        // Bound by the item's key, read fresh from the store: a row never shows
                        // another item's choice after one above it is removed (Hark's build 136
                        // review).
                        let key = record.key
                        Picker(
                            record.name,
                            selection: Binding(
                                get: { leftovers.choices.first { $0.key == key }?.choice ?? record.choice },
                                set: { choice in Task { await leftovers.setChoice(choice, for: record.name) } })
                        ) {
                            ForEach(LeftoverChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        .disabled(!canEdit)
                        .id(key)
                        .accessibilityIdentifier("leftovers.item.\(record.key)")
                        .swipeActions {
                            if canEdit {
                                Button("Remove", role: .destructive) {
                                    Task { await leftovers.removeChoice(for: record.name) }
                                }
                            }
                        }
                        .contextMenu {
                            if canEdit {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    Task { await leftovers.removeChoice(for: record.name) }
                                }
                            }
                        }
                    }
                } header: {
                    DSSectionHeader {
                        Text("Your Items")
                    }
                } footer: {
                    DSSectionFooter {
                        if !leftovers.choices.isEmpty {
                            Text("Swipe to remove one. It goes back to the choice above.")
                        }
                    }
                }
            }
        }
        .dsReadableForm()
        .navigationTitle("Leftovers")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let id = households.current?.household.id { await leftovers?.load(householdID: id) }
        }
    }
}

// MARK: - Put the Groceries Away

/// "Keep what's left?" for what was just bought whose choice is Ask: Keep or Don't keep, with
/// Remember this.
struct KeepWhatsLeftSection: View {
    /// A section of a List (the Pantry tab), or a card in a scroll view (Put the Groceries Away).
    var inList = false
    /// The Pantry tab's search: only the items it finds are asked about while it's typed.
    var search = ""

    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?
    @Environment(HouseholdStore.self) private var households
    @State private var remember: Set<String> = []

    var body: some View {
        if let leftovers, households.access?.can(.pantryEdit) == true {
            let items = LeftoverItem.matching(leftovers.keepWhatsLeft, search: search)
            Group {
                if items.isEmpty {
                    EmptyView()
                } else if inList {
                    Section {
                        ForEach(items) { item in
                            row(item, store: leftovers)
                        }
                    } header: {
                        DSSectionHeader {
                            Text("Keep what’s left?")
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        Text("Keep what’s left?")
                            .font(DS.Typography.sectionTitle)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(items) { item in
                            row(item, store: leftovers)
                        }
                    }
                    .padding(DS.Space.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.Colors.groupedSurface, in: .rect(cornerRadius: DS.Radius.large))
                }
            }
        }
    }

    private func row(_ item: LeftoverItem, store: LeftoversStore) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(item.name)
                .font(.body.weight(.semibold))
            HStack(spacing: DS.Space.m) {
                Button("Keep") {
                    Task { await store.answer(item.name, keep: true, remember: remember.contains(item.key)) }
                }
                .buttonStyle(.dsSecondary(.small))
                .accessibilityLabel("Keep what’s left of \(item.name)")
                Button("Don’t keep") {
                    Task { await store.answer(item.name, keep: false, remember: remember.contains(item.key)) }
                }
                .buttonStyle(.dsSecondary(.small))
                .accessibilityLabel("Don’t keep what’s left of \(item.name)")
            }
            Toggle(
                "Remember this",
                isOn: Binding(
                    get: { remember.contains(item.key) },
                    set: { on in
                        if on { remember.insert(item.key) } else { remember.remove(item.key) }
                    })
            )
            .accessibilityLabel("Remember this for \(item.name)")
        }
    }
}

// MARK: - Marking a meal made

/// What to do with what's left of each item a meal leaves some of: Save the rest or Toss it,
/// with Remember this. An Ask item starts unanswered; a Don't keep item starts on Toss it.
struct MadeLeftoversSheet: View {
    let mealName: String
    let items: [MealLeftover]
    /// The answers by item key, and the items to remember, when Done is tapped.
    let done: (_ answers: [String: LeftoverOnce], _ remember: [MealLeftover: LeftoverOnce]) -> Void

    @State private var answers: [String: LeftoverOnce] = [:]
    @State private var remember: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: DS.Space.s) {
                            Text(item.name)
                                .font(.body.weight(.semibold))
                            Picker(
                                "What’s left of \(item.name)",
                                selection: Binding(
                                    get: { answers[item.key] ?? Self.start(item) },
                                    set: { answers[item.key] = $0 })
                            ) {
                                Text("Save the rest").tag(LeftoverOnce?.some(.keep))
                                Text("Toss it").tag(LeftoverOnce?.some(.toss))
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .accessibilityIdentifier("made.\(item.key)")
                            Toggle(
                                "Remember this",
                                isOn: Binding(
                                    get: { remember.contains(item.key) },
                                    set: { on in
                                        if on { remember.insert(item.key) } else { remember.remove(item.key) }
                                    })
                            )
                            .accessibilityLabel("Remember this for \(item.name)")
                        }
                        .padding(.vertical, DS.Space.xxs)
                    }
                } footer: {
                    DSSectionFooter {
                        Text("Saved items stay in the pantry. Tossed ones come off it.")
                    }
                }
            }
            .navigationTitle("Some Is Left")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { finish() }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    /// Where a row starts: Toss it for Don't keep, nothing for Ask.
    static func start(_ item: MealLeftover) -> LeftoverOnce? {
        item.choice == .dontKeep ? .toss : nil
    }

    private func finish() {
        var chosen: [String: LeftoverOnce] = [:]
        var remembered: [MealLeftover: LeftoverOnce] = [:]
        for item in items {
            guard let answer = answers[item.key] ?? Self.start(item) else { continue }
            chosen[item.key] = answer
            if remember.contains(item.key) { remembered[item] = answer }
        }
        done(chosen, remembered)
    }
}

extension MealLeftover: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// Marks a planned meal made, asking first about what it leaves some of when there's anything
/// to decide (`MadeLeftoversSheet`). Set `entry` to start; it's cleared when the meal is
/// recorded. With nothing to ask, or offline with nothing saved, the meal is recorded at once.
struct MarkMadeWithLeftovers: ViewModifier {
    @Binding var entry: PlanEntry?
    let week: ISOWeek?
    /// Runs after the cooked event is recorded (send it now, refresh the pantry).
    let recorded: () -> Void
    /// Records the meal itself instead, with the answers: the card's "I Made It" holds the event
    /// for its Undo.
    var record: ((PlanEntry, [String: LeftoverOnce]) -> Void)? = nil

    @Environment(EventReporter.self) private var events
    @Environment(LeftoversStore.self) private var leftovers: LeftoversStore?
    @Environment(HouseholdStore.self) private var households
    @State private var asking: Asking?

    struct Asking: Identifiable {
        let entry: PlanEntry
        let items: [MealLeftover]
        var id: String { entry.id }
    }

    func body(content: Content) -> some View {
        content
            .task(id: entry?.id) {
                guard let entry else { return }
                let items = await itemsToAsk(entry)
                if items.isEmpty {
                    record(entry, answers: [:])
                } else {
                    asking = Asking(entry: entry, items: items)
                }
            }
            .dsSheet(item: $asking) { asking in
                MadeLeftoversSheet(mealName: asking.entry.recipe.name, items: asking.items) { answers, remember in
                    self.asking = nil
                    record(asking.entry, answers: answers)
                    if let leftovers, let householdID = households.current?.household.id {
                        Task {
                            for (item, answer) in remember {
                                await leftovers.setChoice(
                                    answer == .keep ? .keep : .dontKeep, for: item.name, householdID: householdID)
                            }
                        }
                    }
                }
            }
    }

    private func itemsToAsk(_ entry: PlanEntry) async -> [MealLeftover] {
        guard let leftovers, let householdID = households.current?.household.id,
            households.access?.can(.pantryEdit) == true
        else { return [] }
        let items = await leftovers.mealLeftovers(
            householdID: householdID, recipeID: entry.recipe.id, entryID: entry.id, servings: entry.servings)
        return Array(items.prefix(EventLimits.leftoverAnswers))
    }

    private func record(_ entry: PlanEntry, answers: [String: LeftoverOnce]) {
        self.entry = nil
        if let record {
            record(entry, answers)
            return
        }
        if let week { events.recipeCooked(entry, week: week, leftovers: answers) }
        recorded()
    }
}

extension View {
    /// Marks `entry` made when it's set, asking about leftovers first (`MarkMadeWithLeftovers`).
    func markMadeWithLeftovers(_ entry: Binding<PlanEntry?>, week: ISOWeek?, recorded: @escaping () -> Void)
        -> some View
    {
        modifier(MarkMadeWithLeftovers(entry: entry, week: week, recorded: recorded))
    }

    /// The same, with `record` recording the meal and its answers itself.
    func markMadeWithLeftovers(
        _ entry: Binding<PlanEntry?>, record: @escaping (PlanEntry, [String: LeftoverOnce]) -> Void
    ) -> some View {
        modifier(MarkMadeWithLeftovers(entry: entry, week: nil, recorded: {}, record: record))
    }
}
