import SwiftUI

/// The Shop tab's first run: what the handoff does, and saving the household's store (Walmart,
/// or Fry's when the API offers it).
struct ShopSetupView: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.appConfiguration) private var configuration

    @State private var storeNumber = ""
    @State private var choice = ShopStoreChoice()
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var isRequestingStore = false

    private var canSave: Bool {
        guard shopping.canEdit, !isSaving else { return false }
        if choice.isKroger { return shopping.kroger != nil && choice.store != nil }
        if choice.isInstacart { return shopping.instacart != nil }
        return shopping.walmart != nil && ShoppingStoreNumber.error(storeNumber) == nil
    }

    private var storeName: String {
        if choice.isKroger { return shopping.krogerName }
        return choice.isInstacart ? "Instacart" : "Walmart"
    }

    private var introText: String {
        if choice.isInstacart {
            return String(
                localized:
                    "Instacart finds each item for you. Pick a store and check out there, then tell \(configuration.displayName) what you ordered so the pantry stays current."
            )
        }
        // Short, so the store fields fit above the tab bar on an iPhone SE (Hark's review item 8).
        return String(
            localized:
                "Pick a \(storeName) product for each ingredient once. Then send each week’s list to your \(storeName) cart and check out there."
        )
    }

    var body: some View {
        Form {
            // Send List first: a household that shops from its own list app never sets up a
            // store, and this is what Shop does for it (Merrill, Nov 30).
            SendListSection(
                week: shopping.week,
                footer: "Send this week’s list to Reminders, AnyList, or anywhere. Or set up a store below.")
            Section {
                // No icon above the title: the store's fields come first on a small iPhone, with
                // their help text in full (Hark's review item 8).
                VStack(spacing: DS.Space.m) {
                    Text("Send This Week’s List to \(storeName)")
                        .font(DS.Typography.title)
                        .dsRestText(.lines, font: DS.Typography.title, inCombinedElement: true)
                    Text(introText)
                        .font(DS.Typography.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .dsRestText(.lines, font: DS.Typography.subheadline, inCombinedElement: true)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Space.s)
                .accessibilityElement(children: .combine)
            }
            if let errorMessage {
                Section {
                    FormErrorLabel(message: errorMessage)
                }
            }
            ShopStoreFields(storeNumber: $storeNumber, choice: $choice, isEditable: shopping.canEdit)
            // Right under the store's fields, in the form rather than pinned over it: a pinned
            // bar sat on the Store Number field or its help text on every screen size (Hark's
            // review item 8, build 122), and a form scrolled to its end still opened that way.
            if shopping.canEdit {
                Section {
                    // Read by the button itself, a little lower in its row: on an iPad on its
                    // side the row's top sat 32 points over the tab bar's edge, and the fade
                    // hid the whole button behind a 30 pt blank band (build 137's QA). Its
                    // capsule still reads whole or not at all.
                    useStoreButton
                        .dsRestText(.whole)
                        .padding(.top, DS.Space.m)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if !shopping.canEdit {
                Section {
                    Text("Ask a household admin or member to set up shopping.")
                        .foregroundStyle(DS.Colors.secondaryText)
                        .dsRestText(.lines, font: .body)
                }
            }
            if RequestStoreRow.isShown(shopping) {
                Section {
                    RequestStoreRow { isRequestingStore = true }
                } footer: {
                    DSSectionFooter {
                        Text(
                            shopping.kroger == nil && shopping.instacart == nil
                                ? "Walmart is the only store we can send a list to today. Tell us where else you shop."
                                : "Tell us where else you shop."
                        )
                        .dsRestText(.lines, font: .footnote)
                    }
                }
            }
        }
        .dsReadableForm()
        .dsSheet(isPresented: $isRequestingStore) {
            // Already on the setup screen, so an available store just closes the sheet.
            RequestStoreSheet(openStoreSetup: {})
        }
        .task {
            await shopping.loadCatalog()
        }
    }

    private var useStoreButton: some View {
        Button(action: save) {
            Group {
                if isSaving {
                    ProgressView()
                } else {
                    Text("Use \(storeName)")
                }
            }
        }
        .buttonStyle(.dsPrimary(fullWidth: true))
        .disabled(!canSave)
    }

    private func save() {
        Task {
            isSaving = true
            defer { isSaving = false }
            errorMessage = nil
            do {
                if choice.isKroger, let store = choice.store {
                    try await shopping.saveStore(provider: ShoppingProviderKey.kroger, store: store)
                } else if choice.isInstacart {
                    try await shopping.saveInstacart(makeDefault: true)
                } else {
                    try await shopping.saveSettings(storeNumber: storeNumber)
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// Which store the setup screens are choosing, and the Kroger store picked from the finder.
struct ShopStoreChoice: Equatable {
    var provider = ShoppingProviderKey.walmart
    var store: ShoppingStoreLocation?

    var isKroger: Bool { provider == ShoppingProviderKey.kroger }
    var isInstacart: Bool { provider == ShoppingProviderKey.instacart }
}

/// The store sections shared by the first run and Store Settings: the store to use, then
/// Walmart's optional store number or Fry's sign-in and store finder.
struct ShopStoreFields: View {
    @Binding var storeNumber: String
    @Binding var choice: ShopStoreChoice
    let isEditable: Bool

    @Environment(ShoppingStore.self) private var shopping
    @Environment(\.appConfiguration) private var configuration

    /// Stores the member can pick between: Walmart, and the Kroger store when offered.
    private var choosable: [ShoppingProvider] { shopping.providers.filter(\.isSupported) }

    var body: some View {
        Section {
            ForEach(shopping.providers) { provider in
                let selected = provider.isSupported && provider.key == choice.provider
                Button {
                    guard provider.isSupported, choice.provider != provider.key else { return }
                    choice = ShopStoreChoice(provider: provider.key)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: DS.Space.hairline) {
                            Text(provider.name)
                                .foregroundStyle(Color.primary)
                            if let summary = provider.bannerSummary {
                                Text(summary)
                                    .font(DS.Typography.footnote)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                        }
                        .dsRestText(.head, font: .body, inCombinedElement: true)
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark")
                                .foregroundStyle(DS.Colors.success)
                                .accessibilityHidden(true)
                        } else if !provider.isSupported {
                            Text("Coming Soon")
                                .font(DS.Typography.subheadline)
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                    }
                }
                .disabled(!isEditable || !provider.isSupported || choosable.count < 2)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if shopping.providers.isEmpty {
                Text("No stores are available right now. Try again later.")
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        } header: {
            DSSectionHeader {
                Text("Store")
                    .dsRestText(.lines, font: .headline)
            }
        } footer: {
            DSSectionFooter {
                if !choice.isKroger, !choice.isInstacart, shopping.walmart?.affiliateTracked == true {
                    Text(
                        ShoppingText.affiliateDisclosure(
                            shopping.walmart?.affiliateDisclosure, appName: configuration.displayName)
                    )
                    .dsRestText(.lines, font: .footnote)
                }
            }
        }
        if choice.isKroger {
            KrogerStoreFields(store: $choice.store, isEditable: isEditable)
        } else if choice.isInstacart {
            InstacartStoreSection()
        } else {
            walmartStoreNumber
        }
    }

    private var walmartStoreNumber: some View {
        WalmartStoreNumberSection(storeNumber: $storeNumber, isEditable: isEditable, showsCommission: false)
    }
}

/// The household's stores: which one is the default, each store's details, adding another,
/// and removing one. Saved products stay with each store on the server.
struct ShopStoreSettingsSheet: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss

    @State private var working: String?
    @State private var errorMessage: String?
    @State private var removing: ShoppingStoreChoice?

    /// Offered stores the household hasn't set up.
    private var addable: [ShoppingProvider] {
        shopping.providers.filter { provider in
            provider.isSupported && shopping.settings?.store(for: provider.key) == nil
        }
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
                    ForEach(shopping.setUpStores) { store in
                        NavigationLink {
                            ShopStoreEditForm(provider: store.provider, isNew: false)
                        } label: {
                            storeRow(store)
                        }
                        .swipeActions {
                            if shopping.canEdit {
                                Button("Remove", role: .destructive) { removing = store }
                                if !store.isDefault {
                                    Button("Make Default") { makeDefault(store) }
                                        .tint(DS.Colors.accent)
                                }
                            }
                        }
                        .contextMenu {
                            if shopping.canEdit {
                                if !store.isDefault {
                                    Button("Make Default", systemImage: "star") { makeDefault(store) }
                                }
                                Button("Remove", systemImage: "trash", role: .destructive) { removing = store }
                            }
                        }
                    }
                } header: {
                    DSSectionHeader {
                        Text("Your Stores")
                    }
                } footer: {
                    DSSectionFooter {
                        if shopping.canSwitchStores {
                            Text(
                                "Your shopping list goes to your default store. To use another store for one week, change it at the top of Shop."
                            )
                        }
                    }
                }
                if shopping.canEdit, !addable.isEmpty {
                    Section {
                        ForEach(addable) { provider in
                            NavigationLink {
                                ShopStoreEditForm(provider: provider.key, isNew: true)
                            } label: {
                                DSIconRow(systemImage: "plus") {
                                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                                        Text("Add \(provider.name)")
                                        if let summary = provider.bannerSummary {
                                            Text(summary)
                                                .font(DS.Typography.footnote)
                                                .foregroundStyle(DS.Colors.secondaryText)
                                        }
                                    }
                                }
                            }
                        }
                    } footer: {
                        DSSectionFooter {
                            Text("Your other stores and their saved products stay as they are.")
                        }
                    }
                }
            }
            .dsReadableForm()
            .navigationTitle("Store Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .disabled(working != nil)
            .confirmationDialog(
                "Remove \(removing.map { shopping.name(of: $0.provider) } ?? "")?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible, presenting: removing
            ) { store in
                Button("Remove", role: .destructive) { remove(store) }
            } message: { _ in
                Text("Its saved products are kept. Add the store again to use them.")
            }
        }
    }

    private func storeRow(_ store: ShoppingStoreChoice) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(shopping.name(of: store.provider))
                if let detail = detail(store) {
                    Text(detail)
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            Spacer()
            if working == store.provider {
                ProgressView()
            } else if store.isDefault {
                Text("Default")
                    .font(DS.Typography.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ store: ShoppingStoreChoice) -> String? {
        if let name = store.storeName, !name.isEmpty { return name }
        if let id = store.storeID { return String(localized: "Store \(id)") }
        return nil
    }

    private func makeDefault(_ store: ShoppingStoreChoice) {
        run(store) { try await shopping.makeDefault(store.provider) }
    }

    private func remove(_ store: ShoppingStoreChoice) {
        run(store) { try await shopping.removeStore(store.provider) }
    }

    private func run(_ store: ShoppingStoreChoice, _ action: @escaping @MainActor () async throws -> Void) {
        Task {
            working = store.provider
            defer { working = nil }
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

/// Adds one store, or changes one already set up: Walmart's optional store number, or the
/// Kroger sign-in and store.
struct ShopStoreEditForm: View {
    let provider: String
    let isNew: Bool

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.appConfiguration) private var configuration
    @Environment(\.dismiss) private var dismiss

    @State private var storeNumber = ""
    @State private var krogerStore: ShoppingStoreLocation?
    @State private var makeDefault = false
    @State private var didStart = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var isKroger: Bool { provider == ShoppingProviderKey.kroger }
    private var isInstacart: Bool { provider == ShoppingProviderKey.instacart }
    private var saved: ShoppingStoreChoice? { shopping.settings?.store(for: provider) }
    private var name: String {
        if isKroger { return shopping.krogerName }
        return isInstacart ? "Instacart" : "Walmart"
    }

    private var hasChanges: Bool {
        if isNew || makeDefault { return true }
        if isInstacart { return false }
        if isKroger { return krogerStore != nil && krogerStore?.storeID != saved?.storeID }
        return ShoppingStoreNumber.normalized(storeNumber) != saved?.storeID
    }

    private var canSave: Bool {
        guard shopping.canEdit, hasChanges, !isSaving else { return false }
        if isInstacart { return shopping.instacart != nil }
        if isKroger { return krogerStore != nil || (!isNew && saved?.storeID != nil) }
        return ShoppingStoreNumber.error(storeNumber) == nil
    }

    var body: some View {
        Form {
            if let errorMessage {
                Section {
                    FormErrorLabel(message: errorMessage)
                }
            }
            if isKroger {
                KrogerStoreFields(
                    store: $krogerStore, isEditable: shopping.canEdit,
                    confirm: StoreConfirm(title: isNew ? "Add \(name)" : "Save", isEnabled: canSave, action: save))
            } else if isInstacart {
                InstacartStoreSection()
            } else {
                walmartStoreNumber
            }
            if shopping.canEdit, saved?.isDefault != true, shopping.settings?.provider != nil {
                Section {
                    Toggle("Make Default", isOn: $makeDefault)
                } footer: {
                    DSSectionFooter {
                        Text("Your shopping list goes to this store unless you choose a different one for a week.")
                    }
                }
            }
        }
        .dsReadableForm()
        .navigationTitle(isNew ? "Add \(name)" : name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save", action: save)
                    .disabled(!canSave)
            }
        }
        .disabled(isSaving)
        .onAppear {
            guard !didStart else { return }
            didStart = true
            if !isKroger, !isInstacart {
                storeNumber = saved?.storeID ?? ""
            }
        }
    }

    private var walmartStoreNumber: some View {
        WalmartStoreNumberSection(
            storeNumber: $storeNumber, isEditable: shopping.canEdit,
            showsCommission: shopping.walmart?.affiliateTracked == true)
    }

    private func save() {
        Task {
            isSaving = true
            defer { isSaving = false }
            errorMessage = nil
            do {
                if isInstacart {
                    if isNew {
                        try await shopping.saveInstacart(makeDefault: makeDefault)
                    } else if makeDefault {
                        try await shopping.makeDefault(provider)
                    }
                } else if isKroger {
                    if let krogerStore {
                        try await shopping.saveStore(provider: provider, store: krogerStore, makeDefault: makeDefault)
                    } else if makeDefault {
                        try await shopping.makeDefault(provider)
                    }
                } else {
                    try await shopping.saveSettings(storeNumber: storeNumber, makeDefault: makeDefault)
                }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// Instacart's part of store setup: there's no store to pick here.
struct InstacartStoreSection: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(\.appConfiguration) private var configuration

    var body: some View {
        Section {
            DSIconRow(systemImage: "storefront") { Text("You pick the store on Instacart each time you shop.") }
        } footer: {
            DSSectionFooter {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text("Instacart finds a product for each item on your list. You can change any of them there.")
                    if shopping.instacart?.affiliateTracked == true {
                        Text(
                            ShoppingText.affiliateDisclosure(
                                shopping.instacart?.affiliateDisclosure, appName: configuration.displayName))
                    }
                }
            }
        }
    }
}

/// The button a store finder shows under the store just picked, so the next step is plain.
struct StoreConfirm {
    let title: String
    let isEnabled: Bool
    let action: () -> Void
}

/// Fry's: the household's sign-in, and its store from the store finder.
struct KrogerStoreFields: View {
    @Binding var store: ShoppingStoreLocation?
    let isEditable: Bool
    /// Shown under a newly picked store; `nil` when the screen's own button is right below.
    var confirm: StoreConfirm? = nil

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.appConfiguration) private var configuration

    @State private var finder = StoreFinderState()
    @State private var didStart = false
    @State private var signInError: String?
    @State private var signInService = StoreSignInService()
    @State private var locator = CoreLocationZIPLocator()

    private var name: String { shopping.krogerName }
    private var selected: ShoppingStoreLocation? { store ?? currentStore }
    private var pickedNew: Bool { store != nil && store?.storeID != currentStore?.storeID }

    var body: some View {
        Section {
            if let signInError {
                FormErrorLabel(message: signInError)
            }
            if shopping.isSignedIn {
                DSIconRow(systemImage: "checkmark.circle.fill", tint: DS.Colors.success) { Text("Signed In") }
                if isEditable {
                    Button("Sign Out", role: .destructive) { run { try await shopping.signOut() } }
                }
            } else if isEditable {
                Button {
                    run { try await shopping.signIn(using: signInService) }
                } label: {
                    if shopping.isConnecting {
                        ProgressView()
                    } else {
                        DSIconRow(systemImage: "person.crop.circle") { Text("Sign In to \(name)") }
                    }
                }
                .disabled(shopping.isConnecting)
            }
        } header: {
            DSSectionHeader {
                Text("\(name) Account")
            }
        } footer: {
            DSSectionFooter {
                Text(
                    "Sign in with your \(name) account so \(configuration.displayName) can add your list to your cart. \(configuration.displayName) never sees your password."
                )
            }
        }
        Section {
            StoreFinderMessage(finder: finder)
            if let selected, !finder.isExpanded {
                Button {
                    withAnimation { finder.isExpanded = true }
                } label: {
                    StoreLocationRow(location: selected, isSelected: true, showsChange: isEditable)
                }
                .disabled(!isEditable)
                .accessibilityHint("Shows other stores to choose from")
                if pickedNew, let confirm {
                    Button(action: confirm.action) {
                        Text(confirm.title)
                    }
                    .buttonStyle(.dsPrimary(fullWidth: true))
                    .disabled(!confirm.isEnabled)
                    .listRowInsets(
                        EdgeInsets(top: DS.Space.s, leading: DS.Space.l, bottom: DS.Space.s, trailing: DS.Space.l))
                }
            } else {
                StoreFinderZIPRow(finder: finder, isEditable: isEditable, find: find, locate: locate)
                if finder.isBusy {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
                if let selected, !finder.stores.contains(where: { $0.storeID == selected.storeID }) {
                    Button {
                        withAnimation { finder.didPick() }
                    } label: {
                        StoreLocationRow(location: selected, isSelected: true)
                    }
                    .disabled(!isEditable)
                }
                ForEach(finder.stores) { location in
                    Button {
                        store = location
                        withAnimation { finder.didPick() }
                    } label: {
                        StoreLocationRow(location: location, isSelected: location.storeID == selected?.storeID)
                    }
                    .disabled(!isEditable)
                }
            }
        } header: {
            DSSectionHeader {
                Text("Your \(name)")
            }
        } footer: {
            DSSectionFooter {
                if finder.isExpanded, selected == nil || finder.hasSearched {
                    Text("Pick the store you shop at. Your list goes to its cart for pickup or delivery.")
                } else {
                    Text("Your list goes to this store’s cart for pickup or delivery.")
                }
            }
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            finder.start(savedZIP: households.storeFinderZIP, hasStore: selected != nil)
            // Coming back to add a store: search the saved ZIP code straight away.
            if selected == nil, finder.isValidZIP, isEditable { find() }
        }
    }

    /// The store already saved, before another is picked.
    private var currentStore: ShoppingStoreLocation? {
        guard let saved = shopping.settings?.store(for: ShoppingProviderKey.kroger), let id = saved.storeID else {
            return nil
        }
        return ShoppingStoreLocation(storeID: id, name: saved.storeName ?? name, address: "")
    }

    private func find() {
        Task {
            await finder.find(
                using: { try await shopping.findStores(zip: $0) },
                remember: { await households.rememberZIP($0) },
                storeName: name,
                message: { ShopErrors.message(for: $0, households: households) })
        }
    }

    private func locate() {
        Task {
            if await finder.fillZIP(with: locator) { find() }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            signInError = nil
            do {
                try await action()
            } catch is CancellationError {
                return
            } catch {
                signInError = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// One store in a finder's list: name, address, and a checkmark on the picked one. Folded
/// down, it also says it can be tapped to change.
struct StoreLocationRow: View {
    let location: ShoppingStoreLocation
    let isSelected: Bool
    var showsChange = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(location.name)
                    .foregroundStyle(Color.primary)
                if !location.address.isEmpty {
                    Text(location.address)
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            Spacer()
            if showsChange {
                Text("Change")
                    .font(DS.Typography.subheadline)
                    .foregroundStyle(DS.Colors.accent)
            }
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundStyle(DS.Colors.success)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A store finder's error, with a way to Settings when location is off.
struct StoreFinderMessage: View {
    let finder: StoreFinderState
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let message = finder.errorMessage {
            FormErrorLabel(message: message)
            if finder.locationDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }
            }
        }
    }
}

/// The ZIP code field: type it or fill it in from where you are, then Find Stores. The number
/// pad has no Return key, so a bar above it has Find Stores and Done.
struct StoreFinderZIPRow: View {
    @Bindable var finder: StoreFinderState
    let isEditable: Bool
    var findTitle: LocalizedStringKey = "Find Stores"
    let find: () -> Void
    let locate: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: DS.Space.m) {
            TextField("ZIP Code", text: $finder.zip, prompt: Text("ZIP Code"))
                .keyboardType(.numberPad)
                .textContentType(.postalCode)
                .submitLabel(.search)
                .focused($isFocused)
                .onSubmit(search)
            Button(action: useLocation) {
                if finder.isLocating {
                    ProgressView()
                } else {
                    Image(systemName: "location")
                }
            }
            .buttonStyle(.borderless)
            .disabled(finder.isBusy)
            .accessibilityLabel("Use My Location")
            // The shared small button: gray while the ZIP code isn't complete, never a faint link
            // that reads like placeholder text (build 121).
            Button(findTitle, action: search)
                .buttonStyle(.dsPrimary(.small))
                .disabled(!finder.isValidZIP || finder.isBusy)
        }
        .disabled(!isEditable)
        .toolbar {
            if isFocused {
                ToolbarItemGroup(placement: .keyboard) {
                    Button(findTitle, action: search)
                        .disabled(!finder.isValidZIP)
                    Spacer()
                    Button("Done") { isFocused = false }
                }
            }
        }
    }

    private func search() {
        guard finder.isValidZIP else { return }
        isFocused = false
        find()
    }

    private func useLocation() {
        isFocused = false
        locate()
    }
}

/// Walmart's optional store number, and a way to look it up near a ZIP code on walmart.com.
/// Walmart doesn't let apps list its stores, so the number is typed in.
struct WalmartStoreNumberSection: View {
    @Binding var storeNumber: String
    let isEditable: Bool
    let showsCommission: Bool

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.appConfiguration) private var configuration
    @Environment(\.openURL) private var openURL

    @State private var finder = StoreFinderState()
    @State private var didStart = false
    @State private var locator = CoreLocationZIPLocator()

    var body: some View {
        Section {
            // "Optional" is in the footer, so it isn't said twice (build 121).
            TextField("Store Number", text: $storeNumber, prompt: Text("For example, 1234"))
                .dsRestText(.lines, font: .body)
                .keyboardType(.numberPad)
                .keyboardDoneButton()
                .disabled(!isEditable)
            if let error = ShoppingStoreNumber.error(storeNumber) {
                FormErrorLabel(message: error)
            }
        } header: {
            DSSectionHeader {
                Text("Store Number")
                    .dsRestText(.lines, font: .headline)
            }
        } footer: {
            DSSectionFooter {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text(
                        "Optional. Your cart uses this store for pickup and delivery. Leave it empty to let Walmart choose."
                    )
                    .dsRestText(.lines, font: .footnote)
                    if showsCommission {
                        Text(
                            ShoppingText.affiliateDisclosure(
                                shopping.walmart?.affiliateDisclosure, appName: configuration.displayName)
                        )
                        .dsRestText(.lines, font: .footnote)
                    }
                }
            }
        }
        if isEditable {
            Section {
                StoreFinderMessage(finder: finder)
                StoreFinderZIPRow(finder: finder, isEditable: isEditable, find: find, locate: locate)
            } header: {
                DSSectionHeader {
                    Text("Find Your Store Number")
                        .dsRestText(.lines, font: .headline)
                }
            } footer: {
                DSSectionFooter {
                    Text(
                        "Opens Walmart’s store finder. The number is on the store’s page, in its web address (walmart.com/store/1234), and near the top of your receipt (ST# 1234)."
                    )
                    .dsRestText(.lines, font: .footnote)
                }
            }
            .onAppear {
                guard !didStart else { return }
                didStart = true
                finder.start(savedZIP: households.storeFinderZIP, hasStore: false)
            }
        }
    }

    private func find() {
        guard let url = WalmartStoreFinder.url(zip: finder.zip) else { return }
        openURL(url)
        let zip = finder.zip
        Task { await households.rememberZIP(zip) }
    }

    private func locate() {
        Task {
            if await finder.fillZIP(with: locator) { find() }
        }
    }
}

/// walmart.com's store finder, opened at a ZIP code.
enum WalmartStoreFinder {
    static func url(zip: String) -> URL? {
        guard ZIPCode.isValid(zip) else { return nil }
        var components = URLComponents(string: "https://www.walmart.com/store-finder")
        components?.queryItems = [URLQueryItem(name: "location", value: zip)]
        return components?.url
    }
}

#Preview("Store Settings") {
    let session = HouseholdPreviewData.session()
    ShopStoreSettingsSheet()
        .environment(HouseholdPreviewData.store(session: session))
        .environment(ShopPreviewData.store(session: session))
}
