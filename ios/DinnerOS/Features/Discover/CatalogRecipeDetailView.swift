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
    /// The ingredient rows in the page's content, where Add to Library starts and where the
    /// scroll view's own space starts on the screen, and how far the page was scrolled when it
    /// last came to rest: the bar's fade is set for the rows there (`IngredientPeek`).
    @State private var peekRows: [String: IngredientPeek.Row] = [:]
    @State private var barFrame = CGRect.zero
    @State private var scrollGlobalTop: CGFloat = 0
    @State private var restScrolled: CGFloat = 0
    /// Whether the page is at rest or settling by itself, not moved by a finger or a fling.
    @State private var isScrollIdle = true
    @State private var rowTops: [String: CGFloat] = [:]
    @State private var rowBottoms: [String: CGFloat] = [:]
    @State private var nameBottoms: [String: CGFloat] = [:]
    /// The bottom of the time and servings line under the name, in the page's content: the bar's
    /// fade starts under it where it can (`IngredientPeek.clearing`).
    @State private var detailsBottom: CGFloat?
    /// The Ingredients heading in the page's content, where the top bar ends on the screen, and
    /// the page's place, for moving a stop to where the bar's fade needs no solid part
    /// (`IngredientPeek.freeShift`).
    @State private var headingTop: CGFloat?
    @State private var headingBottom: CGFloat?
    private var headingFrame: CGRect? {
        guard let headingTop, let headingBottom else { return nil }
        return CGRect(x: 0, y: headingTop, width: 1, height: headingBottom - headingTop)
    }
    @State private var topEdgeGlobal: CGFloat = 0
    @State private var scrollPosition = ScrollPosition(edge: .top)
    /// The space between the ingredient rows, and extra room above their heading, for this screen
    /// (`IngredientPeek.rowGap`, `listGap`): so wherever the page rests a row under the top bar,
    /// and as it opens, Add to Library's edge falls on a row's amount, with no blank band above it
    /// (Hark's build 123 review, round 12).
    @State private var rowGap = IngredientPeek.usualStarterRowGap
    @State private var headingGap: CGFloat = 0
    /// Where the first ingredient row would start without `headingGap`, in the page's content:
    /// taken from the heading's frame and the gap it was laid out with in the same pass, so it
    /// holds still as the gap changes. Taken from the rows, which report a pass later, it read
    /// the gap's own move as a new place to space for, and the iPad in portrait settled on a
    /// 1-point gap and a 36-point blank band.
    @State private var firstRowBase: CGFloat?
    /// The page's text in its content (`dsRestText`): at rest no line lies part way in Add to
    /// Library's fade (`DSRestText.sparing`; Hark's build 123 review, round 12).
    @State private var restTexts = DSRestTextFrames(space: CatalogRecipeDetailView.contentSpace)
    /// Where the navigation bar really ends on the screen, title row and all (`DSTopBar`).
    @State private var windowProbe = DSWindowProbe()
    @State private var navigationBottom: CGFloat = 0
    private static let contentSpace = "CatalogRecipeContent"
    /// An ingredient row's photo: the size of the recipe page's choices (`RecipeCustomizeSection`).
    private static let photoSize: CGFloat = 40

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
                    // Laid out afresh when the list's spacing changes: its rows and the text under
                    // it moved with a changed gap above the heading but kept reporting where they
                    // had been (the Duo's heading 29 points off, half under Add to Library's fade).
                    VStack(alignment: .leading, spacing: DS.Space.l) {
                        ingredients(recipe)
                        steps(recipe)
                    }
                    .id(spacingKey)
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
            // Clear of the Add to Library bar's tallest fade, so the last step comes out of it
            // whole (Hark's build 123 review, round 11).
            .padding(.bottom, IngredientPeek.tallestFade)
            .dsReadableWidth()
            .coordinateSpace(.named(Self.contentSpace))
            .environment(\.dsRestTextFrames, restTexts)
            // Where the scroll view's own space starts on the screen, for the bar's place in it.
            .onGeometryChange(for: CGFloat.self) { proxy in
                (proxy.frame(in: .global).minY - proxy.frame(in: .scrollView).minY).rounded()
            } action: { top in
                if scrollGlobalTop != top { scrollGlobalTop = top }
            }
        }
        .onScrollPhaseChange { _, phase, context in
            // The fade follows the page while nobody moves it: at rest, and while it settles by
            // itself (onto a row, the picker's pin). Its own move ended with no idle phase after
            // it, which left the fade set for where the drag had stopped (Hark's build 123
            // review, round 11: Cooking Oil hidden under the usual fade).
            let followsPage = phase == .idle || phase == .animating
            if isScrollIdle != followsPage { isScrollIdle = followsPage }
            guard phase == .idle else { return }
            measureNavigationBar()
            let geometry = context.geometry
            let scrolled = geometry.contentOffset.y + geometry.contentInsets.top
            if restScrolled != scrolled { withAnimation(.snappy) { restScrolled = scrolled } }
            // At rest the bar's edge crosses the cut ingredient's amount, with no solid band
            // above the bar: the page moves the few points to where it does (Hark's build 123
            // review, round 12, item 1), never cutting a row at the top bar.
            if let shift = restShift(scrolled: scrolled, geometry: geometry) {
                withAnimation(.snappy) { scrollPosition.dsScroll(toY: scrolled + shift) }
            }
        }
        .scrollPosition($scrollPosition)
        // Only while the page is still, so the rows never move under a finger.
        .onChange(of: isScrollIdle ? spacingInputs : nil, initial: true) { _, inputs in
            if let inputs { respace(inputs) }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).minY + proxy.safeAreaInsets.top
        } action: { top in
            if topEdgeGlobal != top { topEdgeGlobal = top }
        }
        .background { DSWindowProbeView(probe: windowProbe).accessibilityHidden(true) }
        .task {
            await Task.yield()
            measureNavigationBar()
        }
        .onChange(of: showsBarTitle) {
            Task { @MainActor in
                await Task.yield()
                measureNavigationBar()
            }
        }
        // The scroll bar shows for a moment on arrival: there's more below the bar.
        .scrollIndicatorsFlash(trigger: recipe != nil)
        // What the list's spacing was worked out from, for the UI tests' log.
        .overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .qaMarker("qa.starterSpacing", label: spacingNote, isShown: true)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentInsets.top
        } action: { _, top in
            scrollTop = top
        }
        // A page that moves without a scroll (it loads, or its layout changes) rests somewhere
        // new: the fade follows.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, scrolled in
            if isScrollIdle, abs(restScrolled - scrolled) > 0.25 { restScrolled = scrolled }
        }
        // Add to Library stays above the tab bar, in the readable column on iPad.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if recipe != nil, isInLibrary || canAdd {
                // Rows and headings fade into the bar instead of being cut by a hard line
                // (Hark's review, build 122 round 4); the page keeps that height clear at its end.
                // The usual fade, not a row's: at a row's height it sat over "20 min · Serves 2"
                // on a short phone with the page at rest, at about 1.7:1 (build 122 round 5).
                // Over the ingredients it starts just under the name of the row it crosses, so the
                // list never looks finished when it goes on (Hark's build 123 review, round 11).
                DSBottomBar(showsDivider: false) { addButton }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .global)
                    } action: { frame in
                        if barFrame != frame { barFrame = frame }
                    }
                    .dsEdgeFade(.top, height: bottomFit.height, eased: true, solid: bottomFit.solid)
            }
        }
        // The small title only once the large one has scrolled off: one title at a time.
        .navigationTitle(showsBarTitle ? (recipe?.name ?? route.name) : "")
        .navigationBarTitleDisplayMode(.inline)
        // Then a solid bar behind it: the system's blurred one showed the page's text smeared
        // behind the title on a large iPhone (Hark's build 123 review, round 12).
        .toolbarBackground(DS.Colors.barBackground, for: .navigationBar)
        .toolbarBackgroundVisibility(showsBarTitle ? .visible : .automatic, for: .navigationBar)
        .modifier(CatalogScrollEdge(isSolid: showsBarTitle))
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
                .dsRestText(.lines, font: DS.Typography.subtitle)
        }
        // The design system's readable gray: the system's secondary gray was under 3:1 here on
        // white at this size (build 122 round 5).
        Text(Self.details(for: recipe))
            .font(.footnote)
            .foregroundStyle(DS.Colors.quietText)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(Self.contentSpace)).maxY
            } action: { bottom in
                if detailsBottom != bottom { detailsBottom = bottom }
            }
            .qaMarker(QAMarkers.metaLine, label: "details", isShown: true)
            .dsRestText(.lines, font: .footnote)
        if let description = recipe.description, !description.isEmpty {
            Text(description)
                .font(.body)
                .dsRestText(.lines, font: .body)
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
            .dsRestText(.whole)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(Self.contentSpace)).minY
            } action: { top in
                if headingTop != top { headingTop = top }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(Self.contentSpace)).maxY
            } action: { bottom in
                if headingBottom != bottom { headingBottom = bottom }
            }
            .onGeometryChange(for: CGFloat.self) { [headingGap] proxy in
                proxy.frame(in: .named(Self.contentSpace)).maxY - headingGap + DS.Space.l
            } action: { base in
                if firstRowBase != base { firstRowBase = base }
            }
            .padding(.top, headingGap)
            // The name, and the amount under it, as on a recipe in the library: the name of the
            // row at the bottom bar shows above its fade, the amount going on under it.
            VStack(alignment: .leading, spacing: rowGap) {
                rows(recipe)
            }
        }
    }

    private func rows(_ recipe: CatalogRecipe) -> some View {
        Group {
            ForEach(recipe.ingredients) { line in
                // Each row's photo, as on the household's copy (Hark's build 124 review: a
                // starter's rows had none). No taller than the name and amount beside it, so the
                // rows keep the height the page's fade is set for (`IngredientPeek`).
                HStack(alignment: .center, spacing: DS.Space.m) {
                    IngredientPhoto(url: line.imageURL, name: line.name, size: Self.photoSize)
                    VStack(alignment: .leading, spacing: DS.Space.hairline) {
                        Text(line.name)
                            .font(.body)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.frame(in: .named(Self.contentSpace)).maxY
                            } action: { bottom in
                                nameBottoms[line.id] = bottom
                                reportRow(line.id)
                            }
                            .qaMarker(QAMarkers.catalogIngredientName, label: line.name, isShown: true)
                        if let amount = line.amounts.first, let text = RecipeFormat.amount(amount) {
                            Text(text)
                                .font(.subheadline)
                                .foregroundStyle(DS.Colors.quietText)
                                .qaMarker(QAMarkers.ingredientAmount, label: line.name, isShown: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("catalogRecipe.ingredient")
                // Top and bottom watched as plain numbers: watched as a frame, the rows kept a
                // place 27 points off once the photos were in (the Duo, build 124).
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named(Self.contentSpace)).minY
                } action: { top in
                    rowTops[line.id] = top
                    reportRow(line.id)
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named(Self.contentSpace)).maxY
                } action: { bottom in
                    rowBottoms[line.id] = bottom
                    reportRow(line.id)
                }
            }
        }
    }

    @ViewBuilder
    private func steps(_ recipe: CatalogRecipe) -> some View {
        if !recipe.steps.isEmpty {
            // Never resting whole above Add to Library with every step hidden under its fade
            // (Hark's build 136 review, item 21): it reads with the first step's line or not at all.
            Text("Steps")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("catalogRecipe.stepsHeading")
                .dsRestText(.heading, font: .title3.bold())
            ForEach(recipe.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text("\(step.index).")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(step.text)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("catalogRecipe.step")
                .dsRestText(.lines, font: .body)
            }
        }
    }

    /// The bar's fade where the page last came to rest: set for the ingredient rows there
    /// (`IngredientPeek.fit`), starting under the time and servings line where that rests just
    /// above it (`IngredientPeek.clearing`).
    private var bottomFit: IngredientPeek.Fit {
        let barTop = barFrame.minY - scrollGlobalTop
        guard barFrame.height > 1 else { return .usual(barTop: barTop) }
        let fit = IngredientPeek.fit(peekRows.values.map { $0.moved(by: -restScrolled) }, barTop: barTop)
        let lines = detailsBottom.map { [$0 - restScrolled] } ?? []
        return IngredientPeek.sparing(
            IngredientPeek.clearing(fit, lineBottom: IngredientPeek.lineToClear(lines, in: fit)),
            blocks: restTexts.blocks(scrolled: restScrolled))
    }

    /// Changes when the list's spacing does (`ingredients`).
    private var spacingKey: String {
        "\(rowGap)|\(headingGap)"
    }

    /// Where the top bar ends, in the scroll view's own space: read from the bar itself
    /// (`DSTopBar`), else the scroll view's safe area. On an iPad the recipe's name sits in a row
    /// under the bar's own frame, and the Ingredients heading rested half under it (Hark's build
    /// 123 review, round 12, item 8); on an SE the safe area's top counted the bar twice, so rows
    /// rested 74 points lower than they meant to and the row above sat half under the bar.
    private var topEdge: CGFloat {
        (navigationBottom > 0 ? navigationBottom : topEdgeGlobal) - scrollGlobalTop
    }

    private func measureNavigationBar() {
        guard let window = windowProbe.window, let bottom = DSTopBar.bottom(in: window) else { return }
        if abs(navigationBottom - bottom) > 0.5 { navigationBottom = bottom }
    }

    /// How far to move the page resting `scrolled` points down (`IngredientPeek.freeShift`).
    private func restShift(scrolled: CGFloat, geometry: ScrollGeometry) -> CGFloat? {
        guard barFrame.height > 1, !peekRows.isEmpty else { return nil }
        let rows = peekRows.values.map { $0.moved(by: -scrolled) }
        var blocks = rows.map { $0.top...$0.bottom }
        if let headingFrame { blocks.append((headingFrame.minY - scrolled)...(headingFrame.maxY - scrolled)) }
        let reachable = geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height
        let offset = geometry.contentOffset.y
        let allowed =
            (-geometry.contentInsets.top - offset)...max(-geometry.contentInsets.top - offset, reachable - offset)
        let topEdge = self.topEdge
        guard
            let shift = IngredientPeek.freeShift(
                rows, blocks: blocks, barTop: barFrame.minY - scrollGlobalTop, topEdge: topEdge,
                restLine: topEdge + IngredientPeek.freeRestInset, allowed: allowed),
            abs(shift) > 0.5
        else { return nil }
        return shift
    }

    /// What the list's spacing turns on, to the half point: the rows' shapes, how far above the
    /// bar a row rests under the top bar, and how far above it the list would start as the page
    /// opens, without the extra room. `nil` before the rows and bar are measured.
    private var spacingInputs: [CGFloat]? {
        guard barFrame.height > 1, !peekRows.isEmpty else { return nil }
        func half(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }
        let rows = peekRows.values.sorted { $0.top < $1.top }
        let shapes = IngredientPeek.Shape.settled(rows.map { IngredientPeek.Shape($0) })
        let barTop = barFrame.minY - scrollGlobalTop
        let restLine = topEdge + IngredientPeek.freeRestInset
        let firstTop = firstRowBase ?? (rows[0].top - headingGap)
        return [half(barTop - restLine), half(barTop - firstTop)]
            + shapes.flatMap { [half($0.height), half($0.nameOffset)] }
    }

    /// The spacing's inputs and result, for the UI tests' log.
    private var spacingNote: String {
        let first = peekRows.values.map(\.top).min() ?? -1
        let fit = bottomFit
        let heads = restTexts.blocks(scrolled: restScrolled).flatMap(DSRestText.heads)
            .filter { $0.upperBound > -200 && $0.lowerBound < fit.barTop + 200 }
            .sorted { $0.lowerBound < $1.lowerBound }
            .map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" }
        return "fade \(Int(fit.fadeTop))-\(Int(fit.solidFrom))-\(Int(fit.barTop)) nav \(navigationBottom) "
            + "safe \(topEdgeGlobal) origin \(scrollGlobalTop) "
            + "blocks \(restTexts.blocks.count) near \(heads.joined(separator: ",")) "
            + "scrolled \(restScrolled) idle \(isScrollIdle) topEdge \(topEdge) inset \(scrollTop) "
            + "bar \(barFrame.minY - scrollGlobalTop) first \(first) gap \(rowGap) heading \(headingGap) "
            + "inputs \(spacingInputs.map { Array($0.prefix(2)) } ?? [])"
    }

    /// Sets `rowGap` and `headingGap` from `spacingInputs`.
    private func respace(_ inputs: [CGFloat]) {
        guard inputs.count >= 4 else { return }
        let shapes = stride(from: 2, to: inputs.count - 1, by: 2).map {
            IngredientPeek.Shape(height: inputs[$0], nameOffset: inputs[$0 + 1])
        }
        let gap = IngredientPeek.rowGap(
            shapes, restSpan: inputs[0], usual: IngredientPeek.usualStarterRowGap)
        let extra = IngredientPeek.listGap(
            shapes, rowGap: gap, topSpan: inputs[1], usual: 0, range: IngredientPeek.starterListGapRange)
        if gap != rowGap { rowGap = gap }
        if extra != headingGap { headingGap = extra }
    }

    private func reportRow(_ id: String) {
        guard let top = rowTops[id], let bottom = rowBottoms[id], let nameBottom = nameBottoms[id] else { return }
        let row = IngredientPeek.Row(top: top, nameBottom: nameBottom, bottom: bottom)
        if peekRows[id] != row { peekRows[id] = row }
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

/// No blurred scroll edge under a solid bar (`toolbarBackground`): on iOS 26 the edge effect
/// still drew the page's text, smeared, behind the title.
private struct CatalogScrollEdge: ViewModifier {
    let isSolid: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(isSolid, for: .top)
        } else {
            content
        }
    }
}
