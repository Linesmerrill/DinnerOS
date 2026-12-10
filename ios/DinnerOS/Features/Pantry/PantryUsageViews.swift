import SwiftUI

/// Opens one pantry item's detail, for example from a notification.
struct PantryItemRoute: Hashable {
    let itemID: String
}

extension PantryEstimateLevel {
    var color: Color {
        switch self {
        case .plenty: DS.Colors.success
        case .low: DS.Colors.warningText
        case .empty: DS.Colors.errorText
        }
    }
}

/// A ring filled to the share of an item estimated to be left.
struct PantryEstimateRing: View {
    let estimate: PantryEstimate
    let diameter: CGFloat

    var body: some View {
        let lineWidth = max(2, diameter * 0.2)
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(estimate.percentRemaining, 0), 100)) / 100)
                .stroke(
                    PantryUsageFormat.level(estimate).color,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// One footnote line of a pantry row with a small icon before it ("~31% left", "Best by"),
/// its icon in one fixed column so every line's text starts at the same place (Hark's build
/// 122 round 5: the ring and the calendar sat at different widths and the text didn't line up).
struct PantryRowIconLine<Icon: View, Content: View>: View {
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let text: () -> Content

    @ScaledMetric(relativeTo: .footnote) private var iconWidth = 16.0

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.xs) {
            icon()
                .frame(width: iconWidth)
            text()
        }
    }
}

/// "◔ ~31% left" under a pantry row's name, with a warning glyph when the estimate had to
/// skip a cooked recipe — otherwise an item that couldn't be counted reads exactly like one
/// that was, which is the one thing the percentage must not imply.
struct PantryEstimateLabel: View {
    let estimate: PantryEstimate
    /// The amount the row already shows, so the estimate doesn't repeat it.
    var shownAmount: String?

    @ScaledMetric(relativeTo: .footnote) private var ringSize = 12.0

    var body: some View {
        PantryRowIconLine {
            PantryEstimateRing(estimate: estimate, diameter: ringSize)
        } text: {
            HStack(spacing: 5) {
                Text(PantryUsageFormat.remainingShort(estimate, besides: shownAmount))
                if PantryUsageFormat.skippedRecipesShort(estimate) != nil {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(DS.Colors.warningText)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(DS.Colors.secondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private var spokenLabel: String {
        let remaining = PantryUsageFormat.remainingSpoken(estimate)
        guard let skipped = PantryUsageFormat.skippedRecipesShort(estimate) else { return remaining }
        return "\(remaining), \(skipped)"
    }
}

/// The usage estimate and recent purchases for one item. Shared by the edit sheet and the
/// read-only detail.
struct PantryUsageSections: View {
    let item: PantryItem
    /// Offers "Enter What You Used" (the edit sheet; the read-only detail doesn't).
    var canRecordUse = false

    @Environment(PantryStore.self) private var pantry
    @ScaledMetric(relativeTo: .headline) private var ringSize = 34.0

    @State private var isRecordingUse = false
    @State private var purchases: [PantryPurchase] = []
    @State private var purchasesPhase = LoadPhase.loading

    private enum LoadPhase: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    var body: some View {
        estimateSection
        purchasesSection
    }

    @ViewBuilder
    private var estimateSection: some View {
        if let estimate = item.estimate {
            Section {
                HStack(spacing: DS.Space.ml) {
                    PantryEstimateRing(estimate: estimate, diameter: ringSize)
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Text(PantryUsageFormat.remainingSpoken(estimate))
                            .font(.headline)
                        Text(PantryUsageFormat.remainingAmount(estimate))
                            .font(.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
                Text(estimate.summary)
                    .font(.subheadline)
                LabeledContent("Recipes", value: PantryUsageFormat.recipeUse(estimate))
                LabeledContent {
                    VStack(alignment: .trailing, spacing: DS.Space.hairline) {
                        Text(PantryUsageFormat.otherUse(estimate))
                        Text(PantryUsageFormat.dailyRate(estimate))
                            .font(.caption)
                    }
                } label: {
                    Text("Other Use")
                }
                LabeledContent {
                    VStack(alignment: .trailing, spacing: DS.Space.hairline) {
                        Text(PantryUsageFormat.threshold(estimate.lowThresholdPercent))
                        Text(PantryUsageFormat.thresholdSource(estimate.thresholdSource))
                            .font(.caption)
                    }
                } label: {
                    Text("Low Alert")
                }
                if let skipped = PantryUsageFormat.skippedRecipes(estimate) {
                    Label(skipped, systemImage: "exclamationmark.circle")
                        .foregroundStyle(DS.Colors.warningText)
                }
                // The way out of "couldn't be counted": say what was used, and the estimate
                // takes it off. Also for anything used outside a recipe.
                if canRecordUse {
                    Button(
                        estimate.skippedRecipes > 0 ? "Enter What the Recipe Used" : "Enter What You Used",
                        systemImage: "minus.circle"
                    ) { isRecordingUse = true }
                    .dsSheet(isPresented: $isRecordingUse) {
                        PantryRecordUseSheet(item: item, estimate: estimate)
                    }
                }
                if item.isEstimatedLow {
                    Label(
                        "We guessed this is running low. Set a status yourself to change it.",
                        systemImage: "chart.line.downtrend.xyaxis"
                    )
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                }
            } header: {
                DSSectionHeader {
                    Text("Usage Estimate")
                }
            } footer: {
                DSSectionFooter {
                    Text(
                        "Some amounts can’t be converted, so they weren’t counted. Enter what you used, or fix the amount left above."
                    )
                }
            }
        } else {
            Section {
                Text("Record an amount or restock this item to estimate what’s left.")
                    .foregroundStyle(DS.Colors.secondaryText)
            } header: {
                DSSectionHeader { Text("Usage Estimate") }
            }
        }
    }

    private var purchasesSection: some View {
        Section {
            switch purchasesPhase {
            case .loading:
                HStack(spacing: DS.Space.s) {
                    ProgressView()
                    Text("Loading purchases…")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .accessibilityElement(children: .combine)
            case .failed(let message):
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    FormErrorLabel(message: message)
                    Button("Try Again") {
                        Task { await loadPurchases() }
                    }
                }
            case .loaded:
                if purchases.isEmpty {
                    Text("No purchases recorded yet.")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                ForEach(purchases) { purchase in
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Text(PantryUsageFormat.purchaseAmount(purchase))
                        Text(
                            "\(PantryUsageFormat.purchaseSource(purchase.source)), \(purchase.purchasedAt.formatted(date: .abbreviated, time: .omitted))"
                        )
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            DSSectionHeader { Text("Recent Purchases") }
        }
        // A restock starts a new cycle, which reloads the history.
        .task(id: "\(item.id) \(item.estimate?.cycleID ?? "") \(item.updatedAt.timeIntervalSince1970)") {
            await loadPurchases()
        }
    }

    private func loadPurchases() async {
        if purchasesPhase != .loaded {
            purchasesPhase = .loading
        }
        do {
            purchases = try await pantry.purchases(ofItemWithID: item.id)
            purchasesPhase = .loaded
        } catch is CancellationError {
            // The next appearance loads again.
        } catch {
            purchasesPhase = .failed(HouseholdStore.message(for: error))
        }
    }
}

/// One item's status, amount, estimate, and purchases, read-only apart from Edit and Restock
/// for members with `pantry.edit`. Opened from a notification, or from the Pantry tab by
/// members who can't edit.
struct PantryItemDetailView: View {
    let itemID: String

    @Environment(PantryStore.self) private var pantry
    @Environment(HouseholdStore.self) private var households

    @State private var sheet: Sheet?

    private enum Sheet: Identifiable {
        case edit(PantryItem)
        case restock(PantryItem)

        var id: String {
            switch self {
            case .edit(let item): "edit-\(item.id)"
            case .restock(let item): "restock-\(item.id)"
            }
        }
    }

    private var item: PantryItem? {
        pantry.items.first { $0.id == itemID }
    }

    private var canEdit: Bool {
        households.access?.can(.pantryEdit) == true
    }

    var body: some View {
        content
            .navigationTitle(item?.displayName ?? String(localized: "Pantry Item"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canEdit, let item {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") { sheet = .edit(item) }
                    }
                }
            }
            .task(id: households.current?.household.id) {
                guard let householdID = households.current?.household.id else { return }
                await pantry.activate(householdID: householdID)
                // A notification can name an item added after the pantry last loaded.
                if pantry.phase == .loaded, item == nil {
                    await pantry.refresh()
                }
            }
            .dsSheet(item: $sheet) { sheet in
                switch sheet {
                case .edit(let item): PantryEditSheet(item: item)
                case .restock(let item): PantryRestockSheet(item: item)
                }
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
            if let item {
                detail(item)
            } else {
                ContentUnavailableView(
                    "No Longer in the Pantry", systemImage: "cabinet",
                    description: Text("Someone may have removed this item."))
            }
        }
    }

    private func detail(_ item: PantryItem) -> some View {
        List {
            if let refreshError = pantry.refreshError {
                FormErrorLabel(message: refreshError)
            }
            Section {
                LabeledContent("Status") {
                    if item.isExpired() {
                        PantryExpiredPill()
                    } else {
                        PantryStatusPill(status: item.status, isEstimated: item.isEstimatedLow)
                    }
                }
                LabeledContent("Amount", value: PantryFormat.amount(item) ?? String(localized: "Not measured"))
                if let size = item.unitSize {
                    LabeledContent("Package Size", value: PantryUsageFormat.unitSize(size))
                }
                if canEdit {
                    Button("Restock / I Bought This", systemImage: "cart.badge.plus") {
                        sheet = .restock(item)
                    }
                }
            }
            PantryUsageSections(item: item)
        }
        .refreshable {
            await pantry.refresh()
        }
    }
}

/// Records that the household bought more of an item ("Restock / I bought this").
struct PantryRestockSheet: View {
    let item: PantryItem
    /// Receives the item as it is after the purchase.
    let onRecorded: (PantryItem) -> Void

    @Environment(PantryStore.self) private var pantry
    @Environment(\.dismiss) private var dismiss

    /// Created once, so trying again after a failure reuses its `clientPurchaseId`.
    @State private var draft: PantryPurchaseDraft
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(item: PantryItem, onRecorded: @escaping (PantryItem) -> Void = { _ in }) {
        self.item = item
        self.onRecorded = onRecorded
        _draft = State(initialValue: PantryPurchaseDraft(item: item))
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
                    TextField("Amount", text: $draft.quantityText, prompt: Text("For example, 2"))
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    Picker("Unit", selection: $draft.unit) {
                        ForEach(PantryUnit.options(including: draft.unit), id: \.self) { code in
                            Text(PantryUnit.pickerLabel(code)).tag(code)
                        }
                    }
                    if let error = draft.quantityError {
                        FormErrorLabel(message: error)
                    }
                } header: {
                    DSSectionHeader {
                        Text("How Much You Bought")
                    }
                } footer: {
                    DSSectionFooter {
                        Text(
                            "The estimate starts over from this amount. Leave it empty to mark the item in stock without tracking it."
                        )
                    }
                }
                if draft.isDiscreteUnit {
                    Section {
                        Toggle("Package Size", isOn: $draft.hasUnitSize.animation())
                        if draft.hasUnitSize {
                            TextField("Each Holds", text: $draft.unitSizeText, prompt: Text("For example, 8"))
                                .keyboardType(.numbersAndPunctuation)
                                .autocorrectionDisabled()
                            Picker("Size Unit", selection: $draft.unitSizeUnit) {
                                ForEach(PantryPurchaseDraft.sizeUnits, id: \.self) { code in
                                    Text(PantryUnit.pickerLabel(code)).tag(code)
                                }
                            }
                            if let error = draft.unitSizeError {
                                FormErrorLabel(message: error)
                            }
                        }
                    } footer: {
                        DSSectionFooter {
                            Text(
                                "Optional. When each one holds a known amount, such as 8 oz, recipes measured that way count too."
                            )
                        }
                    }
                }
            }
            .dsReadableForm()
            .navigationTitle("Restock \(item.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .disabled(!draft.isValid || isSaving)
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        Task {
            isSaving = true
            defer { isSaving = false }
            do {
                let response = try await pantry.recordPurchase(try draft.manualPurchase(itemID: item.id))
                onRecorded(response.item)
                dismiss()
            } catch is CancellationError {
                // Nothing to report.
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }
}

/// An item's own low-stock threshold, or the household's.
struct PantryThresholdFields: View {
    @Binding var draft: PantryItemDraft
    /// The household's threshold, when loaded.
    let householdPercent: Int?

    var body: some View {
        Section {
            Toggle("Use Household Setting", isOn: $draft.usesHouseholdThreshold.animation())
            if draft.usesHouseholdThreshold {
                if let householdPercent {
                    LabeledContent("Mark Low At", value: PantryUsageFormat.threshold(householdPercent))
                }
            } else {
                Stepper(value: $draft.lowThresholdPercent, in: PantrySettings.thresholdRange, step: 5) {
                    LabeledContent("Mark Low At", value: PantryUsageFormat.threshold(draft.lowThresholdPercent))
                }
            }
        } header: {
            DSSectionHeader {
                Text("Low-Stock Alert")
            }
        } footer: {
            DSSectionFooter {
                Text(
                    "When this much of what you bought is used, the estimate marks the item low and notifies the household."
                )
            }
        }
    }
}

/// The household's low-stock threshold, shown as percent used. Read-only without `pantry.edit`.
struct PantryThresholdSheet: View {
    @Environment(PantryStore.self) private var pantry
    @Environment(HouseholdStore.self) private var households
    @Environment(PushNotificationStore.self) private var push: PushNotificationStore?
    @Environment(\.dismiss) private var dismiss

    @State private var percent = PantrySettings.defaultLowThresholdPercent
    @State private var loaded: PantrySettings?
    @State private var loadError: String?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var canEdit: Bool {
        households.access?.can(.pantryEdit) == true
    }

    var body: some View {
        NavigationStack {
            Form {
                content
            }
            .dsReadableForm()
            .navigationTitle("Low-Stock Alerts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canEdit {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }
                            .disabled(loaded == nil || loaded?.lowThresholdPercent == percent || isSaving)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let loaded {
            if let errorMessage {
                Section {
                    FormErrorLabel(message: errorMessage)
                }
            }
            Section {
                if canEdit {
                    Stepper(value: $percent, in: PantrySettings.thresholdRange, step: 5) {
                        LabeledContent("Mark Low At", value: PantryUsageFormat.threshold(percent))
                    }
                    Slider(
                        value: Binding(get: { Double(percent) }, set: { percent = Int($0.rounded()) }),
                        in: 1...100, step: 1
                    ) {
                        Text("Percent Used")
                    } minimumValueLabel: {
                        Text(PantryUsageFormat.threshold(1))
                    } maximumValueLabel: {
                        Text(PantryUsageFormat.threshold(100))
                    }
                    .accessibilityValue(PantryUsageFormat.threshold(percent))
                    if percent != loaded.defaultLowThresholdPercent {
                        Button("Use Default (\(PantryUsageFormat.threshold(loaded.defaultLowThresholdPercent)))") {
                            percent = loaded.defaultLowThresholdPercent
                        }
                    }
                } else {
                    LabeledContent("Mark Low At", value: PantryUsageFormat.threshold(loaded.lowThresholdPercent))
                }
            } footer: {
                DSSectionFooter {
                    Text(
                        "When this much of what you bought is used, the item is marked low and the household gets one alert. Each item can have its own amount."
                    )
                }
            }
        } else if let loadError {
            Section {
                FormErrorLabel(message: loadError)
                Button("Try Again") {
                    Task { await load() }
                }
            }
        } else {
            Section {
                HStack(spacing: DS.Space.s) {
                    ProgressView()
                    Text("Loading…")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func load() async {
        if loaded == nil, let cached = pantry.settings {
            show(cached)
        }
        loadError = nil
        do {
            show(try await pantry.loadSettings())
        } catch is CancellationError {
            // The next appearance loads again.
        } catch {
            if loaded == nil {
                loadError = HouseholdStore.message(for: error)
            }
        }
    }

    private func show(_ settings: PantrySettings) {
        if loaded == nil || percent == loaded?.lowThresholdPercent {
            percent = settings.lowThresholdPercent
        }
        loaded = settings
    }

    private func save() {
        Task {
            isSaving = true
            defer { isSaving = false }
            do {
                try await pantry.updateSettings(lowThresholdPercent: percent)
                dismiss()
                // Setting a low-stock alert is asking to be told, so it's a moment to ask
                // whether that may reach a locked phone. Only asked once per device.
                await push?.requestAuthorizationIfNeeded()
            } catch is CancellationError {
                // Nothing to report.
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }
}

#Preview("Detail") {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        PantryItemDetailView(itemID: "p1")
    }
    .environment(session)
    .environment(HouseholdPreviewData.store(session: session))
    .environment(PantryPreviewData.store(session: session))
}

#Preview("Restock") {
    let session = HouseholdPreviewData.session()
    PantryRestockSheet(item: PantryPreviewData.items[0])
        .environment(PantryPreviewData.store(session: session))
}

#Preview("Threshold") {
    let session = HouseholdPreviewData.session()
    PantryThresholdSheet()
        .environment(HouseholdPreviewData.store(session: session))
        .environment(PantryPreviewData.store(session: session))
}

/// "Enter What You Used": an amount, in any unit, that the server takes off the estimate. Spoons
/// from a jar bought by weight convert by the item's typical density.
struct PantryRecordUseSheet: View {
    let item: PantryItem
    let estimate: PantryEstimate

    @Environment(PantryStore.self) private var pantry
    @Environment(\.dismiss) private var dismiss
    @State private var quantityText = ""
    @State private var unit: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(item: PantryItem, estimate: PantryEstimate) {
        self.item = item
        self.estimate = estimate
        // A skipped recipe usually measured in spoons; otherwise the item's own unit.
        _unit = State(initialValue: estimate.skippedRecipes > 0 ? "tbsp" : estimate.unit)
    }

    private var quantity: String? { try? PantryQuantity.parse(quantityText) }

    var body: some View {
        NavigationStack {
            Form {
                if let errorMessage {
                    Section { FormErrorLabel(message: errorMessage) }
                }
                Section {
                    TextField("Amount", text: $quantityText, prompt: Text("For example, 2"))
                        .keyboardType(.decimalPad)
                        .keyboardDoneButton()
                    Picker("Unit", selection: $unit) {
                        ForEach(PantryUnit.options(including: unit), id: \.self) { code in
                            Text(PantryUnit.pickerLabel(code)).tag(code)
                        }
                    }
                } header: {
                    DSSectionHeader {
                        Text("How Much Did You Use?")
                    }
                } footer: {
                    DSSectionFooter {
                        if let left = PantryUsageFormat.remainingGlance(estimate) {
                            Text("About \(left) left now. This comes off that.")
                        } else {
                            Text("This comes off what’s left.")
                        }
                    }
                }
            }
            .dsReadableForm()
            .navigationTitle(item.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(quantity == nil || isSaving)
                }
            }
            .disabled(isSaving)
        }
        .presentationDetents([.medium])
    }

    private func save() {
        guard let quantity else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await pantry.recordUse(item, quantity: quantity, unit: unit)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
