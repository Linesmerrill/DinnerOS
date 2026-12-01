import SwiftUI

/// One recipe from the global catalog, before the household owns it.
///
/// It is deliberately thinner than `RecipeDetailView`: there are no ratings, no
/// order history, no notes, and no plan bar, because none of those exist until
/// a household adds the recipe to its own library.
struct CatalogRecipeDetailView: View {
    let route: CatalogRecipeRoute

    @Environment(DiscoverStore.self) private var discover
    @Environment(HouseholdStore.self) private var households

    @State private var recipe: CatalogRecipe?
    @State private var loadError: String?
    @State private var isAdding = false
    @State private var addedRecipeID: String?
    @State private var isChoosingReason = false
    @State private var isConfirmingHideCook = false
    @Environment(\.dismiss) private var dismiss

    /// The large title's bottom edge in the scroll view, and where the bar ends.
    @State private var titleBottom: CGFloat = .infinity
    @State private var scrollTop: CGFloat = 0
    /// The text column's width, which the photo matches.
    @State private var columnWidth: CGFloat = 0

    private var showsBarTitle: Bool {
        CatalogRecipeHeader.showsBarTitle(titleBottom: titleBottom, barBottom: scrollTop)
    }

    private var canAdd: Bool {
        households.access?.can(.recipesEdit) == true
    }

    /// This recipe as Household > Hidden Recipes lists it.
    private var hideTarget: HiddenCatalogRecipe {
        HiddenCatalogRecipe(
            catalogRecipeID: route.id, name: recipe?.name ?? route.name,
            imageURLString: recipe?.imageURL?.absoluteString)
    }

    private var isInLibrary: Bool {
        addedRecipeID != nil || recipe?.inLibrary == true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                if let recipe {
                    header(recipe)
                    ingredients(recipe)
                    steps(recipe)
                } else if let loadError {
                    DiscoverErrorRow(message: loadError) {
                        Task { await load() }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, DS.Space.huge)
                }
            }
            .padding(DS.Space.l)
            // Clear of the Add to Library bar's fade, so the last step comes out of it whole.
            .padding(.bottom, DS.Size.edgeFade)
            .dsReadableWidth()
        }
        // The scroll bar shows for a moment on arrival: there's more below the bar.
        .scrollIndicatorsFlash(trigger: recipe != nil)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentInsets.top
        } action: { _, top in
            scrollTop = top
        }
        // Add to Library stays above the tab bar, in the readable column on iPad.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if recipe != nil, isInLibrary || canAdd {
                // Rows and headings fade into the bar instead of being cut by a hard line
                // (Hark's review, build 122 round 4); the page keeps that height clear at its end.
                // The usual fade, not a row's: at a row's height it sat over "20 min · Serves 2"
                // on a short phone with the page at rest, at about 1.7:1 (build 122 round 5).
                DSBottomBar(showsDivider: false) { addButton }
                    .dsEdgeFade(.top)
            }
        }
        // The small title only once the large one has scrolled off: one title at a time.
        .navigationTitle(showsBarTitle ? (recipe?.name ?? route.name) : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    // Hide is undone from Household > Hidden Recipes, so it doesn't ask first.
                    Button("Hide", systemImage: "eye.slash") {
                        Task {
                            // The list shows what happened; this page goes away.
                            if await discover.hide(hideTarget) { dismiss() }
                        }
                    }
                    Button("Report and Hide", systemImage: "flag") { isChoosingReason = true }
                    // Only for a recipe a household shared: a meal kit's has no cook to hide.
                    if recipe?.hidesCook == true {
                        Button("Hide Recipes From This Cook", systemImage: "hand.raised") {
                            isConfirmingHideCook = true
                        }
                    }
                } label: {
                    Label("More", systemImage: TabHeader.moreSystemImage)
                }
                .accessibilityIdentifier("catalogRecipe.more")
            }
        }
        .confirmationDialog(
            "Hide recipes from this cook?", isPresented: $isConfirmingHideCook, titleVisibility: .visible
        ) {
            Button("Hide Their Recipes", role: .destructive) {
                Task {
                    // The list shows the thank-you; this page goes away.
                    if await discover.hideCook(id: route.id) { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won’t see anything they share in Shared Recipes.")
        }
        .confirmationDialog(
            "Why are you reporting this recipe?", isPresented: $isChoosingReason, titleVisibility: .visible
        ) {
            ForEach(recipe?.reportChoices ?? CatalogReportChoice.fallback) { reason in
                Button(reason.label) {
                    Task {
                        // The list shows the thank-you; this page goes away.
                        if await discover.reportAndHide(hideTarget, reason: reason) { dismiss() }
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("We’ll hide it and take a look.")
        }
        .task { await load() }
    }

    @ViewBuilder
    private func header(_ recipe: CatalogRecipe) -> some View {
        // As wide as the text under it, cropped to `DS.Size.heroMaxHeight` on a wide screen: a
        // 4:3 photo held to that height left it narrower than the text on iPad (Hark's review,
        // build 123 item 9).
        RecipeImage(url: recipe.imageURL, title: recipe.name, aspectRatio: nil)
            .frame(maxWidth: .infinity)
            .frame(height: CatalogRecipeHeader.photoHeight(width: columnWidth))
            .clipShape(.rect(cornerRadius: DS.Radius.medium))
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                if width > 0, width != columnWidth { columnWidth = width }
            }
        if recipe.imageURL != nil, let credit = recipe.imageCredit {
            PhotoCreditLine(credit: credit)
        }
        // The name is the heading; the headline ("with Lime Crema") sits under it.
        Text(recipe.name)
            .font(DS.Typography.title)
            .accessibilityAddTraits(.isHeader)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .scrollView).maxY
            } action: { bottom in
                titleBottom = bottom
            }
        if let headline = recipe.headline, !headline.isEmpty {
            Text(headline)
                .font(DS.Typography.subtitle)
                .foregroundStyle(DS.Colors.secondaryText)
        }
        // The design system's readable gray: the system's secondary gray was under 3:1 here on
        // white at this size (build 122 round 5).
        Text(Self.details(for: recipe))
            .font(.footnote)
            .foregroundStyle(DS.Colors.quietText)
        if let description = recipe.description, !description.isEmpty {
            Text(description)
                .font(.body)
        }
    }

    @ViewBuilder
    private var addButton: some View {
        if isInLibrary {
            Label("In Your Library", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        } else if canAdd {
            Button {
                Task { await add() }
            } label: {
                if isAdding {
                    ProgressView()
                } else {
                    Label("Add to Library", systemImage: "plus.circle")
                }
            }
            .buttonStyle(.dsPrimary(fullWidth: true))
            .disabled(isAdding)
        }
    }

    @ViewBuilder
    private func ingredients(_ recipe: CatalogRecipe) -> some View {
        if !recipe.ingredients.isEmpty {
            // How many there are, so a page showing only the first one or two under the photo
            // says the list goes on below Add to Library (Hark's review, build 123 round 2).
            HStack(alignment: .firstTextBaseline) {
                Text("Ingredients")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(CatalogRecipeHeader.ingredientCount(recipe.ingredients.count))
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.quietText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("catalogRecipe.ingredients")
            ForEach(recipe.ingredients) { line in
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(line.name)
                    Spacer(minLength: 8)
                    if let amount = line.amounts.first, let text = RecipeFormat.amount(amount) {
                        Text(text)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.body)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("catalogRecipe.ingredient")
            }
        }
    }

    @ViewBuilder
    private func steps(_ recipe: CatalogRecipe) -> some View {
        if !recipe.steps.isEmpty {
            Text("Steps")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            ForEach(recipe.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text("\(step.index).")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(step.text)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("catalogRecipe.step")
            }
        }
    }

    private func load() async {
        loadError = nil
        do {
            recipe = try await discover.recipe(id: route.id)
        } catch is CancellationError {
            return
        } catch {
            loadError = HouseholdStore.message(for: error)
        }
    }

    private func add() async {
        guard let recipe else { return }
        isAdding = true
        defer { isAdding = false }
        let summary = CatalogSummary(
            id: recipe.id, catalogKey: recipe.catalogKey, source: recipe.source, name: recipe.name,
            headline: recipe.headline, imageURLString: recipe.imageURLString, isAddon: recipe.isAddon,
            totalMinutes: recipe.totalMinutes, cookMinutes: recipe.cookMinutes, timeBand: nil, calories: nil,
            proteinGrams: nil, cuisines: recipe.cuisines, tags: recipe.tags, inLibrary: false,
            libraryRecipeID: nil, reasons: [])
        if await discover.add(summary) {
            addedRecipeID = recipe.id
        }
    }

    /// For example "30 min · Thai · Serves 2".
    static func details(for recipe: CatalogRecipe) -> String {
        var parts: [String] = []
        if let minutes = recipe.displayMinutes {
            parts.append(RecipeFormat.minutes(minutes))
        }
        parts.append(contentsOf: recipe.cuisines.prefix(2))
        if let servings = recipe.servings.first {
            parts.append(String(localized: "Serves \(servings)"))
        }
        return parts.joined(separator: " · ")
    }
}

/// When the shared recipe page's bar shows its small title.
enum CatalogRecipeHeader {
    /// Only once the large title has scrolled fully under the bar.
    static func showsBarTitle(titleBottom: CGFloat, barBottom: CGFloat) -> Bool {
        titleBottom <= barBottom
    }

    /// The count beside the Ingredients heading: "1 item", "9 items".
    static func ingredientCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 item") : String(localized: "\(count) items")
    }

    /// The photo's height for a column `width` wide: 4:3, no taller than `DS.Size.heroMaxHeight`.
    static func photoHeight(width: CGFloat) -> CGFloat {
        min(max(width, 0) * 3 / 4, DS.Size.heroMaxHeight)
    }
}
