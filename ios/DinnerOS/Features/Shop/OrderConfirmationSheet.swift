import SwiftUI

/// "Did you order these?": records the handed-off lines a member ordered as pantry purchases.
/// Walmart doesn't report orders, so the member says what was bought.
///
/// Grouped by meal (`OrderConfirmationGroups`), so each item reads as the thing it's for. A
/// meal whose items are all checked folds down to one row.
struct OrderConfirmationSheet: View {
    let handoff: ShoppingHandoff

    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    /// Optional so previews and other hosts needn't supply one; without it meals have no photo.
    @Environment(PlanStore.self) private var plans: PlanStore?
    @Environment(\.appConfiguration) private var configuration

    @State private var draft: OrderConfirmationDraft
    @State private var isSaving = false
    @State private var errorMessage: String?
    /// Complete meals the member opened again.
    @State private var expanded: Set<String> = []

    /// `prep`: the week's checklist as answered on this phone. Lines put away there were
    /// plainly ordered and are already in the pantry, so they aren't listed.
    init(handoff: ShoppingHandoff, prep: PrepSession? = nil) {
        self.handoff = handoff
        _draft = State(initialValue: OrderConfirmationDraft(handoff: handoff, prep: prep))
    }

    private var groups: OrderConfirmationGroups {
        let plan = plans?.plan
        return OrderConfirmationGroups(
            lines: draft.lines, entries: plan?.week == handoff.week ? plan?.entries : nil,
            weekStartsOn: plans?.weekStartsOn ?? PlanDay.defaultWeekStart)
    }

    var body: some View {
        let groups = groups
        NavigationStack {
            List {
                Section {
                    Text(
                        "\(shopping.providerName) doesn’t tell \(configuration.displayName) what you ordered. Uncheck anything you didn’t buy, and the rest goes in your pantry. Prices are optional; add them now or later from Shop."
                    )
                    .foregroundStyle(DS.Colors.secondaryText)
                    if let errorMessage {
                        FormErrorLabel(message: errorMessage)
                    }
                }
                if !groups.shared.isEmpty {
                    Section {
                        ForEach(groups.shared) { shared in
                            row(shared.line, detail: String(localized: "For \(shared.mealNames.formatted())"))
                        }
                    } header: {
                        DSSectionHeader {
                            Text("For Several Meals")
                        }
                    }
                }
                ForEach(groups.meals) { meal in
                    mealSection(meal)
                }
                if !groups.extras.isEmpty {
                    Section {
                        ForEach(groups.extras) { line in
                            row(line, detail: nil)
                        }
                    } header: {
                        DSSectionHeader {
                            Text("Extras")
                        }
                    }
                }
            }
            .navigationTitle("Did You Order These?")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actions
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
        }
    }

    @ViewBuilder
    private func mealSection(_ meal: OrderConfirmationGroups.Meal) -> some View {
        let checked = meal.lines.filter { draft.isSelected($0) }.count
        let isComplete = checked == meal.lines.count
        let isOpen = !isComplete || expanded.contains(meal.id)
        Section {
            Button {
                guard isComplete else { return }
                if expanded.contains(meal.id) {
                    expanded.remove(meal.id)
                } else {
                    expanded.insert(meal.id)
                }
            } label: {
                OrderMealHeader(meal: meal, checked: checked, isComplete: isComplete, isOpen: isOpen)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isComplete ? (isOpen ? "Hides its items" : "Shows its items") : "")
            if isOpen {
                ForEach(meal.lines) { line in
                    row(line, detail: nil)
                }
            }
        }
    }

    private func row(_ line: ShoppingHandoffLine, detail: String?) -> some View {
        OrderLineRow(
            line: line, detail: detail, isSelected: draft.isSelected(line),
            packages: Binding(
                get: { draft.packages(for: line) },
                set: { draft.setPackages($0, for: line) }),
            priceText: Binding(
                get: { draft.priceText(for: line) },
                set: { draft.setPriceText($0, for: line) }),
            priceError: draft.priceError(for: line),
            toggle: { draft.toggle(line) })
    }

    private var actions: some View {
        VStack(spacing: DS.Space.xxs) {
            Button {
                if let request = draft.confirmRequest {
                    confirm(request)
                }
            } label: {
                Group {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text(draft.confirmTitle)
                    }
                }
            }
            .buttonStyle(.dsPrimary(fullWidth: true))
            .disabled(draft.confirmRequest == nil)
            .accessibilityHint(
                draft.isAllSelected
                    ? "Adds everything to the pantry."
                    : "Adds the checked items to the pantry. The rest weren’t ordered.")

            Button("Not Yet") {
                shopping.dismissConfirmation()
            }
            .buttonStyle(.dsTextLink)
            .disabled(isSaving)
        }
        .padding(.horizontal)
        .padding(.top, DS.Space.m)
        .padding(.bottom, DS.Space.xxs)
        .dsReadableWidth()
        .background(DS.Colors.groupedBackground)
        .overlay(alignment: .top) { Divider() }
    }

    private func confirm(_ request: ConfirmShoppingOrderRequest) {
        Task {
            isSaving = true
            defer { isSaving = false }
            errorMessage = nil
            do {
                // Success clears the store's prompt, which closes this sheet.
                try await shopping.confirm(request, for: handoff)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// A meal's photo, name and day, and how many of its items are checked.
///
/// The count goes under the name, so the name has the row's width: beside it, "Sesame Pork
/// Bowls" wrapped after its first word on a large iPhone (Hark's build 124 review). With no
/// photo the meal's own picture shows, its colors and icon from its name, as on the Menu.
struct OrderMealHeader: View {
    let meal: OrderConfirmationGroups.Meal
    let checked: Int
    let isComplete: Bool
    let isOpen: Bool

    var body: some View {
        HStack(spacing: DS.Space.m) {
            RecipePhoto(
                url: meal.imageURL, aspectRatio: 1, pointWidth: 48, cornerRadius: DS.Radius.medium,
                title: meal.name, showsTitle: false
            )
            .frame(width: 48, height: 48)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(meal.name)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DS.Space.xxs) {
                    if let day = meal.day {
                        Text(day.name())
                            .foregroundStyle(DS.Colors.secondaryText)
                        Text(verbatim: "·")
                            .foregroundStyle(DS.Colors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    if isComplete {
                        Label(
                            OrderMealHeaderText.count(checked: checked, of: meal.lines.count),
                            systemImage: "checkmark.circle.fill"
                        )
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.tint)
                    } else {
                        Text(OrderMealHeaderText.count(checked: checked, of: meal.lines.count))
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                }
                .font(.subheadline)
            }
            Spacer(minLength: DS.Space.s)
            if isComplete {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DS.Colors.quietText)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(Color.primary)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// "1 of 1 ordered", under a meal's name in Did You Order These?
nonisolated enum OrderMealHeaderText {
    static func count(checked: Int, of total: Int) -> String {
        String(localized: "\(checked) of \(total) ordered")
    }
}

private struct OrderLineRow: View {
    let line: ShoppingHandoffLine
    /// For example "For Tacos and Pasta".
    let detail: String?
    let isSelected: Bool
    @Binding var packages: Int
    @Binding var priceText: String
    let priceError: String?
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Button(action: toggle) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(DS.Colors.secondaryText))
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Text(line.name)
                        if let product = ShoppingProductLine.text(
                            product: line.product.displayName, itemName: line.name)
                        {
                            Text(product)
                                .font(.subheadline)
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                        if let detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                        if line.confirmation?.status == .skipped {
                            Text("Marked not ordered")
                                .font(.caption)
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                }
                // Inside a list Button, hierarchical styles resolve against the tint.
                .foregroundStyle(Color.primary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(isSelected ? "Marks it not ordered" : "Marks it ordered")

            if isSelected {
                Stepper(value: $packages, in: ShoppingLimits.packages) {
                    Text(ShoppingText.packages(packages))
                        .font(.subheadline)
                }
                .padding(.leading, 36)
                .accessibilityLabel("Packages of \(line.name) ordered")
                .accessibilityValue(ShoppingText.packages(packages))
                LabeledContent("Price") {
                    TextField("Price", text: $priceText, prompt: Text("Optional"))
                        .keyboardType(.decimalPad)
                        .keyboardDoneButton()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 120)
                }
                .font(.subheadline)
                .padding(.leading, 36)
                .accessibilityLabel("Price paid for \(line.name)")
                if let priceError {
                    FormErrorLabel(message: priceError)
                        .font(.footnote)
                        .padding(.leading, 36)
                }
            }
        }
    }
}

#Preview {
    let session = HouseholdPreviewData.session()
    OrderConfirmationSheet(handoff: ShopPreviewData.handoff)
        .environment(HouseholdPreviewData.store(session: session))
        .environment(ShopPreviewData.store(session: session))
}
