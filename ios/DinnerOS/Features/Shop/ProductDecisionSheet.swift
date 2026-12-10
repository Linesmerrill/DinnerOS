import SwiftUI

/// "Before Opening Walmart": the products this phone found gone from Walmart just before the
/// hand-off. A cart link with a dead item adds nothing for it and says nothing, so Walmart stays
/// closed until each is re-chosen or left out. A product the check couldn't read still goes in:
/// the household picked it on Walmart (docs/shopping-providers.md#checking-saved-products).
struct ProductDecisionSheet: View {
    @Environment(ShoppingStore.self) private var shopping
    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var rechoosing: WalmartChooser.Item?
    @State private var errorMessage: String?

    private var review: ProductCheckReview? { shopping.productReview }

    var body: some View {
        NavigationStack {
            List {
                if let message = errorMessage ?? shopping.linkError {
                    FormErrorLabel(message: message)
                }
                if let review {
                    content(review)
                }
            }
            .navigationTitle("Before Opening Walmart")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        shopping.dismissProductReview()
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                openBar
            }
            .fullScreenCover(
                item: $rechoosing,
                onDismiss: {
                    Task { await shopping.productWasRechosen() }
                },
                content: { item in
                    ChooseInWalmartView(items: [item])
                })
        }
    }

    @ViewBuilder
    private func content(_ review: ProductCheckReview) -> some View {
        let gone = review.gone
        if !gone.isEmpty {
            Section {
                ForEach(gone) { line in
                    ProductDecisionRow(
                        line: line, decision: review.decision(for: line), canChoose: shopping.canEdit,
                        rechoose: { rechoosing = WalmartChooser.Item(rechoosing: line) },
                        decide: { decide($0, line) }, undo: { undo(line) })
                }
            } header: {
                DSSectionHeader {
                    Text("No Longer on Walmart")
                }
            } footer: {
                DSSectionFooter {
                    Text("These can’t go in your cart. Choose a new product or skip them.")
                }
            }
        }
        let unavailable = review.unavailable
        if !unavailable.isEmpty {
            Section {
                ForEach(unavailable) { line in
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Text(line.name)
                        Text(line.productName)
                            .font(.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                DSSectionHeader {
                    Text("Out of Stock")
                }
            } footer: {
                DSSectionFooter {
                    Text("These still go in your cart. They may come back.")
                }
            }
        }
    }

    private var openBar: some View {
        VStack(spacing: DS.Space.s) {
            let remaining = review?.needsDecision.count ?? 0
            Button(action: open) {
                Group {
                    if shopping.isCreatingHandoff {
                        ProgressView()
                    } else {
                        Label("Open Walmart", systemImage: "cart")
                    }
                }
            }
            .buttonStyle(.dsPrimary(fullWidth: true))
            .disabled(remaining > 0 || shopping.isCheckingProducts || shopping.isCreatingHandoff)
            if remaining > 0 {
                Text(
                    remaining == 1
                        ? String(localized: "Choose what to do with 1 item first.")
                        : String(localized: "Choose what to do with \(remaining) items first.")
                )
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
            }
        }
        .padding(DS.Space.l)
        .dsReadableWidth()
        .background(DS.Colors.groupedBackground)
        .overlay(alignment: .top) { Divider() }
    }

    private func decide(_ decision: ProductCheckDecision, _ line: ProductCheckLine) {
        Task { await shopping.decide(decision, for: line.ingredientKey) }
    }

    private func undo(_ line: ProductCheckLine) {
        Task { await shopping.undecide(line.ingredientKey) }
    }

    private func open() {
        errorMessage = nil
        Task {
            do {
                try await shopping.openReviewedInWalmart()
                if !shopping.isReviewingProducts {
                    dismiss()
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = ShopErrors.message(for: error, households: households)
            }
        }
    }
}

/// One gone or unchecked line, with the ways to decide it, or the decision and a way to undo it.
private struct ProductDecisionRow: View {
    let line: ProductCheckLine
    let decision: ProductCheckDecision?
    let canChoose: Bool
    let rechoose: () -> Void
    let decide: (ProductCheckDecision) -> Void
    let undo: () -> Void
    /// Opens the product on Walmart, for an unchecked one.
    var look: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isGone: Bool { line.result.status == .gone }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(line.name)
                    .font(.headline)
                Text(line.productName)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .strikethrough(isGone)
                if let decision {
                    Label(
                        decision == .leaveOut ? "Skipped this time" : "Sending anyway",
                        systemImage: decision == .leaveOut ? "minus.circle" : "checkmark.circle"
                    )
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DS.Colors.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            if canChoose {
                if decision != nil {
                    Button("Undo", action: undo)
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Undo the choice for \(line.name)")
                } else {
                    buttons
                }
            }
        }
        .padding(.vertical, DS.Space.hairline)
    }

    private var buttons: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.s))
            : AnyLayout(HStackLayout(spacing: DS.Space.m))
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            layout {
                Button("Choose Another", action: rechoose)
                    .buttonStyle(.dsSecondary(.small))
                    .accessibilityLabel("Choose a different product for \(line.name)")
                Button("Skip") { decide(.leaveOut) }
                    .buttonStyle(.dsSecondary(.small))
                    .accessibilityLabel("Skip \(line.name) this time")
                if !isGone {
                    Button("Send Anyway") { decide(.sendAnyway) }
                        .buttonStyle(.dsSecondary(.small))
                        .accessibilityLabel("Send \(line.name) anyway")
                }
            }
            if let look {
                Button("See It on Walmart", action: look)
                    .buttonStyle(.borderless)
                    .font(.footnote)
            }
        }
    }
}
