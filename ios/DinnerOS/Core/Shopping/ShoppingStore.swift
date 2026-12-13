import Foundation
import Observation
import os

/// What one week's plan contributes to its grocery list, and so to the Shop tab's match.
///
/// Deliberately not the whole plan: a note, a move to another day, or an `updatedAt` changes
/// the plan without changing a single quantity, and re-matching for those would put a request
/// behind edits that can't affect the list. What's left is what the list is built from — which
/// recipes, at what serving size, with which ingredient swaps.
nonisolated struct PlanGrocerySignature: Equatable, Sendable {
    /// One planned meal, as the grocery list sees it.
    struct Entry: Equatable, Sendable {
        let id: String
        let recipeID: String
        let servings: Int
        let customizations: [PlanEntryCustomization]
    }

    let week: String
    let entries: [Entry]

    init(_ plan: Plan) {
        week = plan.week
        entries = plan.entries.map {
            Entry(
                id: $0.id, recipeID: $0.recipe.id, servings: $0.servings,
                customizations: $0.customizations)
        }
    }
}

/// The current household's store handoff (Walmart, or Fry's through Kroger): store setup, the week's match, cart links, and
/// "Did you order these?" (Phase 8a; docs/shopping-providers.md).
///
/// Main-actor state that lives as long as the app, like `PlanStore`. The match is a preview
/// the API doesn't store, so it's requested again whenever the tab loads, a product is saved,
/// or an order is confirmed. Check-offs live on the device (`GroceryCheckStorage`): the match
/// sends them so checked lines stay out of the cart, and confirming an order checks its lines
/// off so the grocery list doesn't also ask "Add to pantry?" for them.
@Observable
final class ShoppingStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// A handoff's cart links, opened one after another. Each adds to the same Walmart cart.
    struct LinkProgress: Equatable {
        let handoff: ShoppingHandoff
        fileprivate(set) var openedCount = 0

        var total: Int { handoff.cartLinks.count }
        /// The next link to open, from 0; `nil` once every link has been opened.
        var nextIndex: Int? { openedCount < total ? openedCount : nil }
        var isFinished: Bool { openedCount >= total }
    }

    /// The store the shown week shops at: the week's pick, else the household's default. Fry's
    /// (a Kroger store) or Instacart only while the API offers it; otherwise Walmart.
    var provider: String {
        if tripChoice == ShoppingProviderKey.kroger, kroger != nil {
            return ShoppingProviderKey.kroger
        }
        if tripChoice == ShoppingProviderKey.instacart, instacart != nil {
            return ShoppingProviderKey.instacart
        }
        return ShoppingProviderKey.walmart
    }

    private(set) var householdID: String?
    private(set) var week: ISOWeek

    /// The store the shown week shops at: a pick made offline that hasn't been sent yet, or
    /// the saved one.
    private var tripChoice: String? {
        if let pending = pendingTrip(week: week) {
            return pending.provider ?? settings?.provider
        }
        return settings?.tripProvider(week: week.description)
    }

    /// Store picks for a week made without a connection, sent when it's back (`flushTripPicks`).
    /// Saved on the phone so they survive the app closing.
    private(set) var pendingTrips: [PendingTripStore] = []
    /// The shown week's store pick is waiting for a connection.
    var tripPickIsPending: Bool { pendingTrip(week: week) != nil }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isFlushingTrips = false
    static let pendingTripsKey = "shopping.pendingTripStores"

    /// Providers and store settings.
    private(set) var setupPhase: Phase = .idle
    private(set) var providers: [ShoppingProvider] = []
    private(set) var settings: ShoppingSettings?

    /// The shown week's match.
    private(set) var proposalPhase: Phase = .idle
    private(set) var proposal: ShoppingProposal?
    /// Changes the member just made, shown at once and until a match that includes them lands.
    private(set) var holds: [ShoppingHold] = []
    /// Set when a reload failed while content stayed on screen.
    private(set) var refreshError: String?
    /// Package counts the member changed, by `ingredientKey` (line IDs change between matches).
    private(set) var packageOverrides: [String: Int] = [:]
    /// Bumped whenever the shown week's plan changes in a way that changes its grocery list.
    /// The Shop tab's export section rebuilds its grocery list on it, the way the Menu rebuilds
    /// its cards from `planDidChange`.
    private(set) var planRevision = 0

    private(set) var isCreatingHandoff = false
    private(set) var linkProgress: LinkProgress?
    private(set) var linkError: String?
    /// Set when "Open in Walmart" found nothing new to add, so no link was opened.
    private(set) var linkNotice: String?
    /// "Send Again" or "Start Over" is in flight.
    private(set) var isResending = false

    /// The household's signed-in store account, for a store that fills the cart itself.
    private(set) var connection: ShoppingConnection?
    private(set) var isConnecting = false
    /// Set when a send found the store account signed out: the Shop tab asks to sign in.
    private(set) var needsSignIn = false

    /// The shown week's newest handoff with a line still pending, for the banner.
    private(set) var openHandoff: ShoppingHandoff?
    /// The shown week's prep checklist (docs/shopping-providers.md#the-prep-plan). Loaded
    /// whenever the week changes, so both Shop and Pantry can offer it. Answers given on this
    /// phone show at once, laid over the API's copy until it confirms them.
    var prepSession: PrepSession? {
        guard let serverPrepSession, let householdID else { return serverPrepSession }
        return serverPrepSession.applying(
            pendingPrepAnswers.filter { $0.householdID == householdID && $0.week == week.description })
    }
    /// The API's copy of the shown week's prep checklist.
    private var serverPrepSession: PrepSession?
    private(set) var isLoadingPrep = false
    /// Cards answered on this phone that the API hasn't confirmed yet, oldest first, for every
    /// household this device used. Saved on the phone so they survive the app closing.
    private(set) var pendingPrepAnswers: [PendingPrepAnswer] = []
    /// A save that keeps failing, for "Couldn't save Ground Pork. Trying again."
    private(set) var prepSaveProblem: PrepSaveProblem?

    /// An answer the API hasn't taken after a few tries. It's still kept and still retried.
    struct PrepSaveProblem: Equatable {
        let answerID: UUID
        let name: String

        var message: String { String(localized: "Couldn’t save \(name). Trying again.") }
    }

    /// Cards still to answer, in order. Empty when the week needs no prepping, or when the
    /// household has already been through it.
    var openPrepCards: [PrepCard] {
        (prepSession?.cards ?? []).filter { !$0.isAnswered }
    }
    /// The open handoff while it still has something to ask about: `nil` once every line not
    /// yet confirmed was put away on the checklist. A pack put away was plainly ordered and is
    /// already in the pantry, so "Did You Order These?" would only add it twice (Hark's build
    /// 123 review, round 12). Reads the checklist as answered on this phone, so the question
    /// clears the moment the last item is put away, offline or with saves still on their way.
    var handoffToReview: ShoppingHandoff? {
        guard let openHandoff, !openHandoff.linesToReview(after: prepSession).isEmpty else { return nil }
        return openHandoff
    }
    /// The handoff "Did you order these?" asks about. The app shell presents it.
    private(set) var confirmationPrompt: ShoppingHandoff?

    /// The phone's checks of the products the shown week's cart sends, with the member's
    /// decisions (docs/shopping-providers.md#checking-saved-products). Sent with every match and
    /// hand-off, so the Shop tab and the server agree on what's left out and why.
    private(set) var productReview: ProductCheckReview?
    /// "Before Opening Walmart" is showing: some gone or unknown line needs a decision, or the
    /// member hasn't opened Walmart from it yet.
    private(set) var isReviewingProducts = false
    private(set) var isCheckingProducts = false
    /// Products checked so far and how many this check covers, while it runs.
    private(set) var checkProgress: CheckProgress?

    struct CheckProgress: Equatable {
        let done: Int
        let total: Int
    }

    /// The shown week's order state, derived by the API on every read. `remind` is the only
    /// thing the banner keys off; nothing here is inferred from a handoff.
    private(set) var orderReminder: OrderReminder?
    private(set) var isSettingOrdered = false

    private(set) var preferencesPhase: Phase = .idle
    /// Saved products, by ingredient name.
    private(set) var preferences: [ShoppingPreference] = []
    private(set) var preferencesRefreshError: String?

    /// The store catalog behind "Don't see your store?", and this household's requests.
    private(set) var catalogPhase: Phase = .idle
    private(set) var catalog: [ShoppingCatalogItem] = []
    private(set) var storeRequests: [ShoppingStoreRequest] = []
    /// Cleared by a `404`: this API doesn't have the catalog yet, so the section hides instead
    /// of showing an error for something that isn't built.
    private(set) var isCatalogAvailable = true

    /// The shown week's cost, and every handoff of the week (any status) for adding prices.
    private(set) var costPhase: Phase = .idle
    private(set) var weekCost: WeekCost?
    private(set) var weekHandoffs: [ShoppingHandoff] = []
    /// Cleared by a `404`: this API has no cost endpoints yet, so the card hides.
    private(set) var isCostAvailable = true
    /// The cost and savings are part of DinnerOS Plus and this household doesn't have it
    /// (decision 675). Adding prices stays open.
    private(set) var isCostLocked = false
    private(set) var isSavingSpend = false
    private(set) var savingsPhase: Phase = .idle
    private(set) var savings: ShoppingSavings?

    /// `shopping.edit`: store setup, saved products, and handoffs. The API enforces it.
    private(set) var canEdit = false
    /// `pantry.edit`: confirming an order records pantry purchases.
    private(set) var canConfirm = false

    /// This week in the household's time zone, as the Week tab counts it.
    var currentWeek: ISOWeek { .current(in: timeZone, weekStartsOn: weekStartsOn, now: now()) }
    /// The day the household's weeks start on, which decides the dates a week key covers.
    private(set) var weekStartsOn: PlanDay = PlanDay.defaultWeekStart
    var walmart: ShoppingProvider? { providers.first { $0.key == ShoppingProviderKey.walmart } }
    /// The Kroger store this API offers (Fry's), when it offers one.
    var kroger: ShoppingProvider? { providers.first { $0.key == ShoppingProviderKey.kroger && $0.isSupported } }
    /// Instacart, when this API offers it.
    var instacart: ShoppingProvider? {
        providers.first { $0.key == ShoppingProviderKey.instacart && $0.isSupported }
    }
    /// The household's store as the API describes it.
    var activeProvider: ShoppingProvider? { providers.first { $0.key == provider } }
    /// "Walmart", "Fry's", or the Kroger banner of the household's store ("Ralphs"), for the
    /// Shop tab's words.
    var providerName: String { name(of: provider) }
    /// The Kroger store's name in setup: the household's own brand once it picked a store
    /// ("Ralphs"), otherwise the provider's ("Fry's", or "Kroger" when it serves several).
    var krogerName: String {
        if let name = settings?.store(for: ShoppingProviderKey.kroger)?.providerName, !name.isEmpty { return name }
        return kroger?.name ?? "Fry's"
    }
    /// What the app calls one of the stores: the household's own brand, else the provider's.
    func name(of provider: String) -> String {
        if let name = settings?.store(for: provider)?.providerName, !name.isEmpty { return name }
        return providers.first { $0.key == provider }?.name ?? "Walmart"
    }
    /// The stores the household set up that the API offers, default first.
    var setUpStores: [ShoppingStoreChoice] {
        let offered = (settings?.stores ?? []).filter { store in
            switch store.provider {
            case ShoppingProviderKey.kroger: kroger != nil
            case ShoppingProviderKey.instacart: instacart != nil
            default: walmart != nil
            }
        }
        return offered.filter(\.isDefault) + offered.filter { !$0.isDefault }
    }
    /// More than one store is set up, so a week can pick which one it shops at.
    var canSwitchStores: Bool { setUpStores.count > 1 }
    /// The shown week shops at the default store.
    var isDefaultTrip: Bool { settings?.provider == provider }
    /// The store fills its cart from the API (Fry's): no links to open, no product checks.
    var writesCart: Bool { activeProvider?.writesCart == true }
    /// The week's store makes a page of the list (Instacart) rather than filling a cart.
    var opensListPage: Bool { activeProvider?.opensListPage == true }
    var isSignedIn: Bool { connection?.connected == true }
    var isConfigured: Bool { settings?.store(for: provider) != nil }
    var affiliateTracked: Bool { proposal?.affiliateTracked ?? walmart?.affiliateTracked ?? false }
    var readyLines: [ShoppingHandoffLine] { proposal?.lines ?? [] }
    var hasPackageEdits: Bool { !packageOverrides.isEmpty }

    /// Packages the next "Open in Walmart" adds for a line: its count, less what the week's
    /// hand-off already put in the cart.
    func addPackages(for line: ShoppingHandoffLine) -> Int {
        max(packages(for: line) - line.sentPackages, 0)
    }

    /// Packages in the cart beyond the line's count, which a link can't take back.
    func removePackages(for line: ShoppingHandoffLine) -> Int {
        max(line.sentPackages - packages(for: line), 0)
    }

    /// Lines the next "Open in Walmart" adds something for.
    var linesToAdd: [ShoppingHandoffLine] {
        readyLines.filter { addPackages(for: $0) > 0 }
    }

    /// This week's list already went to Walmart and nothing new would be added.
    var isEverythingInCart: Bool {
        proposal?.cart != nil && !readyLines.isEmpty && linesToAdd.isEmpty
    }

    /// Link progress for a handoff of the shown week.
    var weekLinkProgress: LinkProgress? {
        guard let linkProgress, linkProgress.handoff.week == week.description else { return nil }
        return linkProgress
    }

    /// After an order is confirmed, because it changed the pantry. The app refreshes the
    /// pantry and the unread count here.
    @ObservationIgnored var onPantryChanged: (@MainActor () async -> Void)?

    @ObservationIgnored private var prepGeneration = 0
    /// Sends `pendingPrepAnswers`, one at a time. Owned by the store, so closing the checklist
    /// never cancels a save.
    @ObservationIgnored private var prepFlushTask: Task<Void, Never>?
    /// Bumped for each new sender, so one stopped by a sign-out can't clear its successor.
    @ObservationIgnored private var prepFlushGeneration = 0
    /// The wait before the next try; cancelled to try again at once.
    @ObservationIgnored private var prepRetryWait: Task<Void, Never>?
    /// Waits between tries of a save that failed: short at first, then every 30 seconds.
    @ObservationIgnored let prepRetryDelays: [Duration] = [
        .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30),
    ]
    /// Failed tries in a row before the checklist says a save is having trouble.
    @ObservationIgnored let prepProblemAfter = 3
    static let pendingPrepAnswersKey = "shopping.pendingPrepAnswers"
    @ObservationIgnored private let session: AuthSession
    @ObservationIgnored private let api: ShoppingAPI?
    @ObservationIgnored private let checks: any GroceryCheckStorage
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let openURL: @MainActor (URL) async -> Bool
    /// How the waits between save tries pass; the tests wake it themselves.
    @ObservationIgnored private let sleep: (Duration) async throws -> Void
    /// Checks saved products on Walmart from this phone. Without one (previews), every product
    /// is unknown and still goes in: only a product Walmart says is gone holds the cart.
    @ObservationIgnored private let productCheck: (any WalmartProductChecking)?
    @ObservationIgnored private var timeZone: TimeZone = .autoupdatingCurrent
    /// The user the state was loaded for, so another sign-in never sees it.
    @ObservationIgnored private var userID: String?
    /// Handoffs answered "Not yet": not asked about again when the app returns until their
    /// links are opened again or the app relaunches. The banner still offers them.
    @ObservationIgnored private var dismissedHandoffIDs: Set<String> = []
    /// Incremented when the household or user changes, so a slow response can't write into
    /// the new scope.
    @ObservationIgnored private var scope = 0
    /// Incremented by every match, so an older match can't replace a newer one.
    @ObservationIgnored private var proposalGeneration = 0
    /// What each week's plan last contributed to its grocery list, so a plan that merely
    /// arrived again doesn't cost a match. Kept per week because `planDidChange` is handed
    /// every week's plan, not only the shown one.
    @ObservationIgnored private var planSignatures: [String: PlanGrocerySignature] = [:]
    /// The week whose cost was last asked for, so changes refresh it only once it's shown.
    @ObservationIgnored private var costWeek: ISOWeek?

    private static let logger = Logger(subsystem: "DinnerOS", category: "shopping")

    init(
        session: AuthSession, api: ShoppingAPI?, checks: any GroceryCheckStorage,
        now: @escaping () -> Date = Date.init, openURL: @escaping @MainActor (URL) async -> Bool,
        productCheck: (any WalmartProductChecking)? = nil, defaults: UserDefaults = .standard,
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.defaults = defaults
        self.sleep = sleep
        if let data = defaults.data(forKey: Self.pendingTripsKey),
            let saved = try? JSONDecoder().decode([PendingTripStore].self, from: data)
        {
            pendingTrips = saved
        }
        if let data = defaults.data(forKey: Self.pendingPrepAnswersKey),
            let saved = try? JSONDecoder().decode([PendingPrepAnswer].self, from: data)
        {
            pendingPrepAnswers = saved
        }
        self.session = session
        self.api = api
        self.checks = checks
        self.now = now
        self.openURL = openURL
        self.productCheck = productCheck
        week = .current(in: .autoupdatingCurrent, weekStartsOn: PlanDay.defaultWeekStart, now: now())
    }

    /// A store frozen in the given state, for SwiftUI previews. It has no network access.
    static func preview(
        session: AuthSession, settings: ShoppingSettings?, providers: [ShoppingProvider],
        proposal: ShoppingProposal? = nil, openHandoff: ShoppingHandoff? = nil, preferences: [ShoppingPreference] = [],
        catalog: [ShoppingCatalogItem] = [], storeRequests: [ShoppingStoreRequest] = [],
        orderReminder: OrderReminder? = nil
    ) -> ShoppingStore {
        let store = ShoppingStore(session: session, api: nil, checks: InMemoryGroceryChecks(), openURL: { _ in false })
        store.householdID = "household-preview"
        store.userID = session.currentUser?.id
        store.settings = settings
        store.providers = providers
        store.setupPhase = .loaded
        if let proposal {
            store.week = ISOWeek(proposal.week) ?? store.week
            store.proposal = proposal
            store.proposalPhase = .loaded
        }
        store.openHandoff = openHandoff
        store.orderReminder = orderReminder
        store.preferences = preferences
        store.preferencesPhase = .loaded
        store.catalog = catalog
        store.storeRequests = storeRequests
        store.catalogPhase = .loaded
        store.canEdit = true
        store.canConfirm = true
        return store
    }

    // MARK: - Household

    /// Shows `householdID`, starting at this week in `timeZone`. Another household or user
    /// clears what was loaded. Loads nothing; the Shop tab loads when it appears.
    ///
    /// A new `weekStartsOn` for the same household drops the shown week's match, cost, and order
    /// state, since the server moved meals whose dates now fall in a neighbouring week; the next
    /// `load()` asks again. When this week was shown, the new this week is shown instead.
    func activate(householdID: String, timeZone: TimeZone, weekStartsOn: PlanDay) {
        let wasCurrent = week == currentWeek
        let startChanged = weekStartsOn != self.weekStartsOn
        self.timeZone = timeZone
        self.weekStartsOn = weekStartsOn
        let currentUserID = session.currentUser?.id
        guard householdID != self.householdID || currentUserID != userID else {
            if startChanged {
                resetWeek(to: wasCurrent ? currentWeek : week)
                planSignatures = [:]
                savingsPhase = .idle
                savings = nil
            }
            return
        }
        clear()
        self.householdID = householdID
        userID = currentUserID
        week = currentWeek
        // Answers given before the app last closed go now.
        startPrepSaves()
    }

    func setPermissions(canEdit: Bool, canConfirm: Bool) {
        self.canEdit = canEdit
        self.canConfirm = canConfirm
        if !canConfirm {
            confirmationPrompt = nil
        }
    }

    // MARK: - Loading

    /// Loads what the Shop tab needs and isn't loaded: providers and store settings, then the
    /// week's match and open handoff once a store is set.
    func load() async {
        if setupPhase != .loaded {
            await loadSetup(showingProgress: true)
        }
        guard setupPhase == .loaded, isConfigured else { return }
        if proposal == nil || proposalPhase != .loaded {
            await loadProposal(clearing: true)
        }
        await refreshOpenHandoff(presenting: false)
        await refreshOrderReminder()
    }

    /// The match as the member sees it: `proposal` with their unsaved and just-saved changes on.
    var shownProposal: ShoppingProposal? { proposal?.applying(holds) }

    /// Shows a change before it's sent.
    func addHold(_ hold: ShoppingHold) { holds.append(hold) }

    /// The server has it. The hold stays until a match read after this point comes back.
    func markSaved(_ id: UUID) {
        guard let index = holds.firstIndex(where: { $0.id == id }) else { return }
        holds[index].savedAt = proposalGeneration
    }

    /// The change failed, so the line goes back.
    func dropHold(_ id: UUID) { holds.removeAll { $0.id == id } }

    /// Pull to refresh: content stays on screen until the responses arrive.
    func reload() async {
        await loadSetup(showingProgress: false)
        guard isConfigured else { return }
        await loadProposal(clearing: false)
        await refreshOpenHandoff(presenting: false)
        await refreshOrderReminder()
    }

    /// Shows `newWeek` and matches it. Changed package counts belong to the previous week.
    func show(week newWeek: ISOWeek) async {
        if newWeek != week {
            let previous = provider
            resetWeek(to: newWeek)
            if provider != previous {
                forgetStoreState()
            }
        }
        await load()
    }

    /// Forgets the shown week's match, handoff, order state, and cost, and shows `newWeek`.
    private func resetWeek(to newWeek: ISOWeek) {
        proposalGeneration += 1
        week = newWeek
        proposal = nil
        holds = []
        proposalPhase = .idle
        refreshError = nil
        packageOverrides = [:]
        linkError = nil
        linkNotice = nil
        openHandoff = nil
        productReview = nil
        isReviewingProducts = false
        // Each week has its own order state; the previous week's must not linger.
        orderReminder = nil
        clearWeekCost()
    }

    func showCurrentWeek() async {
        await show(week: currentWeek)
    }

    private func loadSetup(showingProgress: Bool) async {
        guard let api, let householdID else { return }
        let started = scope
        if showingProgress || setupPhase != .loaded {
            setupPhase = .loading
        }
        do {
            let loadedProviders = try await session.authorized { token in try await api.providers(accessToken: token) }
            let loadedSettings = try await session.authorized { token in
                try await api.settings(householdID: householdID, accessToken: token)
            }
            guard started == scope else { return }
            let previous = setupPhase == .loaded ? provider : nil
            providers = loadedProviders
            settings = loadedSettings
            // Someone else may have picked another store for the week.
            if let previous, previous != provider {
                forgetStoreState()
            }
            setupPhase = .loaded
            if kroger != nil {
                await refreshConnection()
            }
        } catch is CancellationError {
            if started == scope, setupPhase == .loading { setupPhase = .idle }
        } catch {
            guard started == scope else { return }
            Self.logger.notice("Shopping setup load failed: \(Self.describe(error), privacy: .public)")
            let message = Self.message(for: error)
            if setupPhase == .loaded {
                refreshError = message
            } else {
                setupPhase = .failed(message)
            }
        }
    }

    private func loadProposal(clearing: Bool) async {
        guard let api, let householdID, isConfigured else { return }
        proposalGeneration += 1
        let started = (proposalGeneration, scope)
        let week = week
        let provider = provider
        let request = ShoppingMatchRequest(checkedOffKeys: checkedOffKeys(for: week), productChecks: productChecks)
        if clearing || proposal == nil {
            proposal = nil
            proposalPhase = .loading
        }
        do {
            let loaded = try await session.authorized { token in
                try await api.match(
                    householdID: householdID, week: week, provider: provider, request: request, accessToken: token)
            }
            guard started == (proposalGeneration, scope) else { return }
            proposal = loaded
            // This match was read after those changes were saved, so it already has them.
            holds.removeAll { hold in hold.savedAt.map { started.0 > $0 } ?? false }
            refreshError = nil
            proposalPhase = .loaded
            let readyKeys = Set(loaded.lines.map(\.ingredientKey))
            packageOverrides = packageOverrides.filter { readyKeys.contains($0.key) }
        } catch is CancellationError {
            if started == (proposalGeneration, scope), proposalPhase == .loading { proposalPhase = .idle }
        } catch {
            guard started == (proposalGeneration, scope) else { return }
            Self.logger.notice("Shopping match failed: \(Self.describe(error), privacy: .public)")
            let message = Self.message(for: error)
            if proposalPhase == .loaded {
                refreshError = message
            } else {
                proposalPhase = .failed(message)
            }
        }
    }

    // MARK: - Store settings

    /// Sets up Walmart with an optional store number; empty text clears the store. `makeDefault`
    /// false adds Walmart without changing the default.
    func saveSettings(storeNumber: String, makeDefault: Bool = true) async throws {
        let request = UpdateShoppingSettingsRequest(
            provider: ShoppingProviderKey.walmart, storeID: ShoppingStoreNumber.normalized(storeNumber),
            makeDefault: makeDefault)
        try await save(request)
        Self.logger.info("Shopping store saved")
    }

    /// Sets up Instacart, which has no store of its own: the member picks one on Instacart.
    func saveInstacart(makeDefault: Bool) async throws {
        try await save(
            UpdateShoppingSettingsRequest(
                provider: ShoppingProviderKey.instacart, storeID: nil, makeDefault: makeDefault))
        Self.logger.info("Instacart set up")
    }

    /// Sets up a store from the store finder (Fry's), keeping its name for display.
    func saveStore(provider: String, store: ShoppingStoreLocation, makeDefault: Bool = true) async throws {
        let request = UpdateShoppingSettingsRequest(
            provider: provider, storeID: store.storeID,
            storeName: String(store.name.prefix(ShoppingLimits.maxStoreNameLength)), makeDefault: makeDefault)
        try await save(request)
        Self.logger.info("Shopping store saved from the store finder")
    }

    private func save(_ request: UpdateShoppingSettingsRequest) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let saved = try await session.authorized { token in
            try await api.updateSettings(householdID: householdID, settings: request, accessToken: token)
        }
        guard started == scope else { return }
        await apply(saved)
    }

    /// Shops the shown week at `provider`, one of the household's stores. The other store's
    /// saved products and cart stay as they are.
    func shop(at provider: String) async throws {
        guard provider != self.provider else { return }
        let (api, householdID) = try requireHousehold()
        let week = week
        let pick = provider == settings?.provider ? nil : provider
        let started = scope
        let previous = self.provider
        do {
            let saved = try await session.authorized { token in
                try await api.setTripStore(householdID: householdID, week: week, provider: pick, accessToken: token)
            }
            guard started == scope else { return }
            Self.logger.info("Shopping trip store changed")
            dropPendingTrip(householdID: householdID, week: week.description)
            await apply(saved)
        } catch let error as APIError where UsualsStore.isUnreachable(error) {
            // Offline: show the pick now and send it when the connection is back.
            guard started == scope else { return }
            dropPendingTrip(householdID: householdID, week: week.description)
            pendingTrips.append(PendingTripStore(householdID: householdID, week: week.description, provider: pick))
            if pendingTrips.count > 20 { pendingTrips.removeFirst(pendingTrips.count - 20) }
            savePendingTrips()
            Self.logger.notice("Shopping trip store queued until the API can be reached")
            if self.provider != previous {
                forgetStoreState()
                await loadProposal(clearing: true)
            }
        }
    }

    /// Sends store picks made offline. Stops at the first the API still can't be reached
    /// for; one it refuses (the store was removed meanwhile) is dropped.
    func flushTripPicks() async {
        guard let api, !isFlushingTrips, !pendingTrips.isEmpty else { return }
        isFlushingTrips = true
        defer { isFlushingTrips = false }
        while let next = pendingTrips.first {
            guard let week = ISOWeek(next.week) else {
                pendingTrips.removeFirst()
                continue
            }
            do {
                let saved = try await session.authorized { token in
                    try await api.setTripStore(
                        householdID: next.householdID, week: week, provider: next.provider, accessToken: token)
                }
                pendingTrips.removeFirst()
                savePendingTrips()
                if next.householdID == householdID { await apply(saved) }
            } catch let error as APIError where UsualsStore.isUnreachable(error) {
                return
            } catch is CancellationError {
                return
            } catch {
                Self.logger.notice("Dropped a queued store pick the API refused")
                pendingTrips.removeFirst()
                savePendingTrips()
                if next.householdID == householdID { await reload() }
            }
        }
    }

    private func pendingTrip(week: ISOWeek) -> PendingTripStore? {
        guard let householdID else { return nil }
        return pendingTrips.last { $0.householdID == householdID && $0.week == week.description }
    }

    private func dropPendingTrip(householdID: String, week: String) {
        let before = pendingTrips.count
        pendingTrips.removeAll { $0.householdID == householdID && $0.week == week }
        if pendingTrips.count != before { savePendingTrips() }
    }

    private func savePendingTrips() {
        if pendingTrips.isEmpty {
            defaults.removeObject(forKey: Self.pendingTripsKey)
        } else if let data = try? JSONEncoder().encode(pendingTrips) {
            defaults.set(data, forKey: Self.pendingTripsKey)
        }
    }

    /// Makes one of the household's stores the one weeks shop at.
    func makeDefault(_ provider: String) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let saved = try await session.authorized { token in
            try await api.setDefaultStore(householdID: householdID, provider: provider, accessToken: token)
        }
        guard started == scope else { return }
        await apply(saved)
    }

    /// Takes a store off the household's list. Its saved products stay on the server, so
    /// setting it up again brings them back.
    func removeStore(_ provider: String) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let saved = try await session.authorized { token in
            try await api.removeStore(householdID: householdID, provider: provider, accessToken: token)
        }
        guard started == scope else { return }
        await apply(saved)
    }

    /// Shows saved settings. A new store for the shown week drops what belonged to the old one
    /// and matches again; the same store still matches again, since its store number changes
    /// every cart link.
    private func apply(_ saved: ShoppingSettings) async {
        let previous = provider
        settings = saved
        if provider != previous {
            forgetStoreState()
            await loadProposal(clearing: true)
        } else {
            await loadProposal(clearing: proposal == nil)
        }
        await refreshOpenHandoff(presenting: false)
    }

    /// Forgets what belongs to the store the shown week used to shop at: its match, cart
    /// progress, product checks, and saved products. The server keeps all of it.
    private func forgetStoreState() {
        proposalGeneration += 1
        proposal = nil
        proposalPhase = .idle
        refreshError = nil
        packageOverrides = [:]
        linkProgress = nil
        linkError = nil
        linkNotice = nil
        openHandoff = nil
        productReview = nil
        isReviewingProducts = false
        preferencesPhase = .idle
        preferences = []
        preferencesRefreshError = nil
    }

    // MARK: - Signed-in store

    /// Reads whether the household signed in to its Kroger store. Best effort.
    func refreshConnection() async {
        guard let api, let householdID, kroger != nil else { return }
        let started = scope
        do {
            let loaded = try await session.authorized { token in
                try await api.connection(
                    householdID: householdID, provider: ShoppingProviderKey.kroger, accessToken: token)
            }
            guard started == scope else { return }
            connection = loaded
            if loaded.connected { needsSignIn = false }
        } catch is CancellationError {
        } catch {
            Self.logger.notice("Store connection check failed: \(Self.describe(error), privacy: .public)")
        }
    }

    /// Signs in to the Kroger store on its own page. Returns false when the member cancelled.
    @discardableResult
    func signIn(using service: StoreSignInService) async throws -> Bool {
        let (api, householdID) = try requireHousehold()
        guard !isConnecting else { return false }
        isConnecting = true
        defer { isConnecting = false }
        let start = try await session.authorized { token in
            try await api.connect(householdID: householdID, provider: ShoppingProviderKey.kroger, accessToken: token)
        }
        guard let url = start.authorizeURL else { throw StoreSignInService.SignInError.couldNotStart }
        let callback: URL
        do {
            callback = try await service.signIn(at: url, callbackScheme: start.callbackScheme)
        } catch StoreSignInService.SignInError.cancelled {
            return false
        }
        switch ShoppingConnectResult(callback: callback) {
        case .connected:
            Self.logger.info("Store account connected")
            await refreshConnection()
            return true
        case .cancelled:
            return false
        case .failed:
            throw StoreConnectError.failed
        }
    }

    /// Forgets the household's Kroger store account.
    func signOut() async throws {
        let (api, householdID) = try requireHousehold()
        try await session.authorized { token in
            try await api.disconnect(householdID: householdID, provider: ShoppingProviderKey.kroger, accessToken: token)
        }
        connection = connection.map {
            ShoppingConnection(provider: $0.provider, connected: false, connectedBy: nil, connectedAt: nil)
        }
    }

    /// The Kroger store's locations near a ZIP code.
    func findStores(zip: String) async throws -> [ShoppingStoreLocation] {
        let (api, householdID) = try requireHousehold()
        return try await session.authorized { token in
            try await api.stores(
                householdID: householdID, provider: ShoppingProviderKey.kroger, zip: zip, accessToken: token)
        }
    }

    /// Searches the household's store for products.
    func searchProducts(_ query: String) async throws -> [ShoppingSearchProduct] {
        let (api, householdID) = try requireHousehold()
        let provider = provider
        return try await session.authorized { token in
            try await api.searchProducts(householdID: householdID, provider: provider, query: query, accessToken: token)
        }
    }

    // MARK: - Package counts

    func packages(for line: ShoppingHandoffLine) -> Int {
        packageOverrides[line.ingredientKey] ?? line.packages
    }

    /// Changes a ready line's count, within 1–99. Setting it back to the match's count
    /// forgets the change.
    func setPackages(_ count: Int, for line: ShoppingHandoffLine) {
        let clamped = min(max(count, ShoppingLimits.packages.lowerBound), ShoppingLimits.packages.upperBound)
        packageOverrides[line.ingredientKey] = clamped == line.packages ? nil : clamped
    }

    /// Something was left out or put back — here, on the grocery list, or on a recipe — so what
    /// the week buys changed. The match is read again so the totals and package counts show the
    /// new need at once; a count the member changed for an ingredient whose need just changed is
    /// dropped, because it was chosen for the old amount; and the export section rebuilds.
    func groceryDidChange(forgettingCountsFor keys: Set<String> = []) async {
        for key in keys {
            packageOverrides[key] = nil
        }
        planRevision += 1
        guard proposalPhase == .loaded, isConfigured else { return }
        await loadProposal(clearing: false)
    }

    /// The handoff body. Without changes it's the match's defaults. Once a count changed it
    /// names every ready line, because `lines` replaces the default candidates, with
    /// `packages` only where the member changed it.
    var handoffRequest: ShoppingMatchRequest {
        let keys = checkedOffKeys(for: week)
        guard hasPackageEdits else { return ShoppingMatchRequest(checkedOffKeys: keys, productChecks: productChecks) }
        let lines = readyLines.prefix(ShoppingLimits.maxKeys).map {
            ShoppingLineSelection(ingredientKey: $0.ingredientKey, packages: packageOverrides[$0.ingredientKey])
        }
        return ShoppingMatchRequest(lines: Array(lines), checkedOffKeys: keys, productChecks: productChecks)
    }

    private var productChecks: [ShoppingProductCheckReport]? {
        guard let reports = productReview?.reports, !reports.isEmpty else { return nil }
        return Array(reports.prefix(ShoppingLimits.maxKeys))
    }

    // MARK: - Checking products on Walmart

    /// The products a check covers: every line the next "Open in Walmart" adds, every line
    /// waiting on a decision, and every line left out because of its check, so a decision stays
    /// visible and can be taken back.
    var productsToCheck: [ProductCheckLine] {
        guard let proposal else { return [] }
        let pending = WalmartProductResult.unknown(.outOfTime, at: now())
        var lines = linesToAdd.map {
            ProductCheckLine(
                ingredientKey: $0.ingredientKey, name: $0.name, productID: $0.product.productID,
                productName: $0.product.displayName, productURL: URL(string: $0.product.productURLString),
                result: pending)
        }
        let decided: Set<ShoppingExclusionReason> = [.leftOutGone, .leftOutUnverified, .excluded]
        for line in proposal.excluded where line.reason.needsDecision || decided.contains(line.reason) {
            guard let product = line.product, !lines.contains(where: { $0.ingredientKey == line.ingredientKey })
            else { continue }
            lines.append(
                ProductCheckLine(
                    ingredientKey: line.ingredientKey, name: line.name, productID: product.productID,
                    productName: product.displayName, productURL: URL(string: product.productURLString),
                    result: pending))
        }
        return lines
    }

    /// Checks the products the cart covers on Walmart and returns the review, keeping what
    /// `previous` knew about products that haven't changed. `refreshing` skips the phone's cache
    /// (Check Again). `nil` when the household or week changed meanwhile.
    private func checkProducts(refreshing: Set<String>, keeping previous: ProductCheckReview?) async
        -> ProductCheckReview?
    {
        let started = scope
        let week = week
        let candidates = productsToCheck
        var review = (previous ?? ProductCheckReview(lines: [])).replacingLines(candidates)
        guard !candidates.isEmpty else { return review }
        isCheckingProducts = true
        checkProgress = CheckProgress(done: 0, total: candidates.count)
        defer {
            if started == scope {
                isCheckingProducts = false
                checkProgress = nil
            }
        }
        let ids = candidates.map(\.productID)
        let refreshIDs = Set(candidates.filter { refreshing.contains($0.ingredientKey) }.map(\.productID))
        let results: [String: WalmartProductResult]
        if let productCheck {
            results = await productCheck.check(ids, refreshing: refreshIDs) { [weak self] done, total in
                guard let self, started == self.scope else { return }
                self.checkProgress = CheckProgress(done: done, total: total)
            }
        } else {
            results = [:]
        }
        guard started == scope, week == self.week else { return nil }
        for line in candidates {
            review.update(results[line.productID] ?? .unknown(.network, at: now()), for: line.ingredientKey)
        }
        return review
    }

    /// Records a decision about a gone or unknown line, then matches again so the Shop tab
    /// shows it.
    func decide(_ decision: ProductCheckDecision, for ingredientKey: String) async {
        guard productReview?.decide(decision, for: ingredientKey) == true else { return }
        Self.logger.info("Product check decision: \(decision.rawValue, privacy: .public)")
        await loadProposal(clearing: false)
    }

    /// Leaves a line out from the Shop tab, where it shows as needing a decision. The line's
    /// last check (the server's) is what's decided about when this phone hasn't checked it.
    func leaveOut(_ line: ShoppingExcludedLine) async {
        if productReview?.lines.contains(where: { $0.ingredientKey == line.ingredientKey }) != true {
            guard let product = line.product else { return }
            let status = WalmartProductStatus(rawValue: line.check?.status ?? "") ?? .unknown
            let result = WalmartProductResult(status: status, checkedAt: line.check?.checkedAt ?? now())
            let entry = ProductCheckLine(
                ingredientKey: line.ingredientKey, name: line.name, productID: product.productID,
                productName: product.displayName, productURL: URL(string: product.productURLString), result: result)
            let lines = (productReview?.lines ?? []) + [entry]
            productReview = (productReview ?? ProductCheckReview(lines: [])).replacingLines(lines)
            productReview?.update(result, for: line.ingredientKey)
        }
        await decide(.leaveOut, for: line.ingredientKey)
    }

    /// Takes a decision back ("Put Back"): the line needs one again.
    func undecide(_ ingredientKey: String) async {
        productReview?.undecide(ingredientKey)
        await loadProposal(clearing: false)
    }

    /// "Check Again": checks these lines' products once more, skipping the phone's cache.
    func checkAgain(_ ingredientKeys: Set<String>) async {
        guard !isCheckingProducts else { return }
        guard let checked = await checkProducts(refreshing: ingredientKeys, keeping: productReview) else { return }
        productReview = checked
        await loadProposal(clearing: false)
    }

    /// A product was re-chosen from "Before Opening Walmart": the week is matched again (saving
    /// did that) and the new product is checked.
    func productWasRechosen() async {
        guard let checked = await checkProducts(refreshing: [], keeping: productReview) else { return }
        productReview = checked
        await loadProposal(clearing: false)
    }

    /// Closes "Before Opening Walmart". Decisions made there are kept for the week.
    func dismissProductReview() {
        isReviewingProducts = false
    }

    /// "Open Walmart" from "Before Opening Walmart", once every gone and unknown line is decided.
    func openReviewedInWalmart() async throws {
        guard let review = productReview, review.canOpen else { return }
        isReviewingProducts = false
        try await sendHandoff()
    }

    // MARK: - Handoff

    /// Sends the shown week's list to its Walmart hand-off and opens the first cart link.
    ///
    /// Walmart's link adds to whatever the cart holds and DinnerOS can't read that cart, so the
    /// API keeps what the week already sent and links only what's new. When nothing is, no
    /// link opens and `linkNotice` says everything is already in the cart. The week is matched
    /// again afterwards so the sent lines move under "In Walmart Cart" on every phone.
    ///
    /// First this phone checks the products the cart sends on Walmart. A gone line must be
    /// re-chosen or left out in "Before Opening Walmart" (`isReviewingProducts`), and nothing
    /// opens until each is. One it couldn't check goes in: the household picked it (decision 639). The results and decisions go with the hand-off, and the API
    /// never puts a gone or left-out product in a link.
    func openInWalmart() async throws {
        _ = try requireHousehold()
        guard !isCreatingHandoff, !isCheckingProducts else { return }
        linkError = nil
        linkNotice = nil
        // A store whose cart the API fills checks its own products, and Instacart matches by
        // name: nothing to read here.
        if writesCart || opensListPage {
            try await sendHandoff()
            return
        }
        // Send Anyway is asked again for each send; leaving a line out holds for the week.
        var previous = productReview
        for line in previous?.lines ?? [] where previous?.decision(for: line) == .sendAnyway {
            previous?.undecide(line.ingredientKey)
        }
        guard let review = await checkProducts(refreshing: [], keeping: previous) else { return }
        productReview = review
        guard review.canOpen else {
            Self.logger.info("Hand-off held: \(review.needsDecision.count, privacy: .public) products need a decision")
            isReviewingProducts = true
            await loadProposal(clearing: false)
            return
        }
        isReviewingProducts = false
        try await sendHandoff()
    }

    /// Sends the shown week's list, with the product checks, and opens the first cart link.
    private func sendHandoff() async throws {
        let (api, householdID) = try requireHousehold()
        guard !isCreatingHandoff else { return }
        let week = week
        let provider = provider
        let request = handoffRequest
        let started = scope
        isCreatingHandoff = true
        linkError = nil
        linkNotice = nil
        let handoff: ShoppingHandoff
        do {
            handoff = try await session.authorized { token in
                try await api.createHandoff(
                    householdID: householdID, week: week, provider: provider, request: request, accessToken: token)
            }
        } catch let error as APIError where error.code == "products_need_decision" {
            // The list changed under the check (a product re-chosen on another phone): check
            // again and ask, rather than fail.
            guard started == scope else { return }
            isCreatingHandoff = false
            await loadProposal(clearing: false)
            if let checked = await checkProducts(refreshing: [], keeping: productReview) {
                productReview = checked
                isReviewingProducts = true
            }
            return
        } catch let error as APIError where error.code == "provider_not_connected" {
            // The store's sign-in ran out: ask to sign in, then the member sends again.
            guard started == scope else { return }
            isCreatingHandoff = false
            needsSignIn = true
            connection = ShoppingConnection(provider: provider, connected: false, connectedBy: nil, connectedAt: nil)
            return
        } catch let error as APIError where error.code == "nothing_to_send" {
            // Every line with a product was left out: say so on the Shop tab rather than
            // failing inside a sheet that has already closed.
            guard started == scope else { return }
            isCreatingHandoff = false
            isReviewingProducts = false
            linkNotice = String(localized: "Nothing to add to your cart. You skipped every item that has a product.")
            await loadProposal(clearing: false)
            return
        } catch {
            if started == scope { isCreatingHandoff = false }
            throw error
        }
        guard started == scope else { return }
        isCreatingHandoff = false
        Self.logger.info("Shopping handoff sent with \(handoff.cartLinks.count, privacy: .public) links")
        if handoff.status == .open, handoff.week == self.week.description {
            openHandoff = handoff
        }
        guard !handoff.cartLinks.isEmpty else {
            linkProgress = nil
            linkNotice = ShoppingText.everythingInCart(in: providerName, listPage: opensListPage)
            await loadProposal(clearing: false)
            return
        }
        linkProgress = LinkProgress(handoff: handoff)
        dismissedHandoffIDs.remove(handoff.id)
        if writesCart {
            linkNotice = ShoppingText.addedToCart(in: providerName)
        }
        await openNextCartLink()
        if handoff.week == self.week.description {
            await loadProposal(clearing: false)
        }
    }

    /// "Send Again": the member removed a line from the Walmart cart, so the next "Open in
    /// Walmart" adds it in full. The week is matched again, which moves it back to Ready.
    func sendAgain(_ line: ShoppingHandoffLine) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let week = week
        let provider = provider
        isResending = true
        defer {
            if started == scope { isResending = false }
        }
        try await session.authorized { token in
            try await api.sendLineAgain(
                householdID: householdID, week: week, provider: provider, ingredientKey: line.ingredientKey,
                accessToken: token)
        }
        guard started == scope, week == self.week else { return }
        Self.logger.info("Shopping line will be sent again")
        linkNotice = nil
        await loadProposal(clearing: false)
    }

    /// "Start Over": forgets what this week sent (the member emptied the Walmart cart) and
    /// sends every line again.
    func startOverAndSendEverything() async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let week = week
        let provider = provider
        isResending = true
        do {
            try await session.authorized { token in
                try await api.startOverHandoff(
                    householdID: householdID, week: week, provider: provider, accessToken: token)
            }
        } catch {
            if started == scope { isResending = false }
            throw error
        }
        guard started == scope, week == self.week else { return }
        isResending = false
        Self.logger.info("Shopping handoff started over")
        linkProgress = nil
        linkNotice = nil
        openHandoff = nil
        confirmationPrompt = nil
        await loadProposal(clearing: false)
        try await openInWalmart()
    }

    /// Opens the handoff's next cart link in Walmart (the app when installed, otherwise Safari).
    func openNextCartLink() async {
        guard var progress = linkProgress, let index = progress.nextIndex else { return }
        guard let url = progress.handoff.cartLinks[index].url else {
            linkError = String(localized: "This cart link is invalid. Try opening \(providerName) again.")
            return
        }
        let opened = await openURL(url)
        guard linkProgress?.handoff.id == progress.handoff.id else { return }
        if opened {
            progress.openedCount += 1
            dismissedHandoffIDs.remove(progress.handoff.id)
            linkProgress = progress
            linkError = nil
        } else {
            linkError = String(localized: "Couldn’t open \(providerName). Try again.")
        }
    }

    // MARK: - Did you order these?

    /// The app came back to the foreground, often from Walmart: asks about the week's open
    /// handoff, unless its links aren't all opened yet or the member said "Not yet".
    func appDidBecomeActive() async {
        retryPrepSavesNow()
        await refreshOpenHandoff(presenting: true)
    }

    /// Reads the shown week's newest open handoff for the banner and, when `presenting`, asks
    /// about it. Best effort: a failure keeps the last state and is only logged.
    func refreshOpenHandoff(presenting: Bool) async {
        guard let api, let householdID else { return }
        let started = scope
        let week = week
        do {
            let items = try await session.authorized { token in
                try await api.handoffs(householdID: householdID, week: week, status: .open, accessToken: token)
            }
            guard started == scope, week == self.week else { return }
            let latest = items.first { $0.status == .open }
            openHandoff = latest
            if let prompt = confirmationPrompt, prompt.id != latest?.id {
                confirmationPrompt = nil
            }
            guard presenting, let latest, canConfirm, confirmationPrompt == nil,
                !dismissedHandoffIDs.contains(latest.id), !latest.linesToReview(after: prepSession).isEmpty
            else { return }
            if let progress = linkProgress, progress.handoff.id == latest.id, !progress.isFinished {
                return
            }
            confirmationPrompt = latest
        } catch is CancellationError {
            return
        } catch {
            Self.logger.notice("Open handoff check failed: \(Self.describe(error), privacy: .public)")
        }
    }

    // MARK: - Prep plan

    /// Loads the shown week's prep checklist. A failure is quiet: the checklist is an offer,
    /// and an error about a missing offer helps nobody. An API without the endpoint simply
    /// leaves `prepSession` nil, so nothing is shown.
    func loadPrepSession() async {
        guard let api, let householdID else { return }
        prepGeneration += 1
        let started = prepGeneration
        let week = week
        isLoadingPrep = true
        defer { if started == prepGeneration { isLoadingPrep = false } }
        do {
            let loaded = try await session.authorized { token in
                try await api.prepSession(householdID: householdID, week: week, accessToken: token)
            }
            guard started == prepGeneration, week == self.week else { return }
            serverPrepSession = loaded
        } catch is CancellationError {
        } catch {
            Self.logger.notice("Prep session failed to load: \(Self.describe(error), privacy: .public)")
        }
    }

    /// Finishes a card: the week's need stays out of the freezer and the rest is sealed in
    /// `portions`, or the suggested count when that is nil. Shown at once and saved in the
    /// background (`startPrepSaves`); the API is idempotent per hand-off line, so a retry
    /// never seals twice.
    func completePrepCard(_ card: PrepCard, portions: Int?) {
        answerPrepCard(card, as: .done, portions: portions)
    }

    /// "Not this one." Records nothing in the pantry and leaves the card in the list. Shown at
    /// once and saved in the background.
    func skipPrepCard(_ card: PrepCard) {
        answerPrepCard(card, as: .skipped, portions: nil)
    }

    private func answerPrepCard(_ card: PrepCard, as status: PrepCardStatus, portions: Int?) {
        guard let householdID else { return }
        pendingPrepAnswers.append(
            PendingPrepAnswer(
                householdID: householdID, week: week.description, cardID: card.id, name: card.name,
                status: status, portions: portions))
        savePrepAnswers()
        startPrepSaves()
    }

    /// Try Again, a connection that came back, or the app coming forward: the next try goes
    /// now instead of after its wait.
    func retryPrepSavesNow() {
        prepRetryWait?.cancel()
        startPrepSaves()
    }

    /// Starts sending the waiting answers unless that's already happening.
    func startPrepSaves() {
        guard api != nil, prepFlushTask == nil, !pendingPrepAnswers.isEmpty else { return }
        prepFlushGeneration += 1
        let generation = prepFlushGeneration
        prepFlushTask = Task { [weak self] in await self?.sendPrepAnswers(generation: generation) }
    }

    /// Sends the waiting answers oldest first, so two answers to one card land in the order they
    /// were given. A failed save is tried again after a wait, and keeps its place: nothing
    /// behind it jumps ahead. One the API refuses outright (the card is gone) is dropped.
    private func sendPrepAnswers(generation: Int) async {
        defer { if generation == prepFlushGeneration { prepFlushTask = nil } }
        guard let api else { return }
        var failures = 0
        var froze = false
        while let next = pendingPrepAnswers.first, generation == prepFlushGeneration, !Task.isCancelled {
            guard let week = ISOWeek(next.week) else {
                dropPrepAnswer(next)
                continue
            }
            do {
                let result = try await session.authorized { token in
                    switch next.status {
                    case .skipped:
                        try await api.skipPrepCard(
                            householdID: next.householdID, week: week, cardID: next.cardID, accessToken: token)
                    case .done, .pending:
                        try await api.completePrepCard(
                            householdID: next.householdID, week: week, cardID: next.cardID,
                            portions: next.portions, accessToken: token)
                    }
                }
                failures = 0
                dropPrepAnswer(next)
                if next.householdID == householdID { apply(result, for: week) }
                if next.status == .done { froze = true }
            } catch is CancellationError {
                break
            } catch let error as APIError where Self.isRefused(error) {
                Self.logger.notice("Dropped a prep answer the API refused: \(Self.describe(error), privacy: .public)")
                failures = 0
                dropPrepAnswer(next)
                if next.householdID == householdID, next.week == self.week.description { await loadPrepSession() }
            } catch AuthSessionError.signedOut {
                break
            } catch {
                failures += 1
                Self.logger.notice("Prep answer didn’t save: \(Self.describe(error), privacy: .public)")
                if failures >= prepProblemAfter, pendingPrepAnswers.first?.id == next.id {
                    prepSaveProblem = PrepSaveProblem(answerID: next.id, name: next.name)
                }
                let delay: Duration =
                    prepRetryDelays.isEmpty ? .seconds(30) : prepRetryDelays[min(failures, prepRetryDelays.count) - 1]
                let sleep = sleep
                let wait = Task<Void, Never> { try? await sleep(delay) }
                prepRetryWait = wait
                await wait.value
                prepRetryWait = nil
            }
        }
        // Finishing a card writes a frozen pantry item, so the pantry and the bell follow, once
        // for the lot and never in the checklist's way.
        if froze, let onPantryChanged {
            Task { await onPantryChanged() }
        }
    }

    private func dropPrepAnswer(_ answer: PendingPrepAnswer) {
        pendingPrepAnswers.removeAll { $0.id == answer.id }
        if prepSaveProblem?.answerID == answer.id { prepSaveProblem = nil }
        savePrepAnswers()
    }

    private func savePrepAnswers() {
        if pendingPrepAnswers.isEmpty {
            defaults.removeObject(forKey: Self.pendingPrepAnswersKey)
        } else if let data = try? JSONEncoder().encode(pendingPrepAnswers) {
            defaults.set(data, forKey: Self.pendingPrepAnswersKey)
        }
    }

    /// A 4xx the same request would get again: the card or week is gone. Not a 401 (signed
    /// out), a 408 or a 429, which are worth another try.
    private static func isRefused(_ error: APIError) -> Bool {
        switch error {
        case .server(let status, _, _, _):
            return (400..<500).contains(status) && ![401, 408, 429].contains(status)
        case .decoding:
            // It saved; only the answer didn't read. The checklist reloads instead.
            return true
        case .transport, .invalidResponse:
            return false
        }
    }

    /// The API's copy after a save. A response for another week, or from before a load that
    /// started later, is left out; answers still waiting stay laid over it.
    private func apply(_ result: PrepCardResult, for week: ISOWeek) {
        guard week == self.week else { return }
        prepGeneration += 1
        isLoadingPrep = false
        serverPrepSession = result.session
    }

    /// Asks about the open handoff now, from the banner.
    func reviewOpenHandoff() {
        guard canConfirm, let handoffToReview else { return }
        confirmationPrompt = handoffToReview
    }

    /// "Not yet": closes the question without recording anything.
    func dismissConfirmation() {
        guard let prompt = confirmationPrompt else { return }
        dismissedHandoffIDs.insert(prompt.id)
        confirmationPrompt = nil
    }

    /// Records what was ordered. A `409` (another confirmation in progress) is retried once;
    /// confirming is idempotent per line, so a retry never records twice. Afterwards the
    /// confirmed lines are checked off on this device, the pantry refreshes, and the week is
    /// matched again.
    @discardableResult
    func confirm(_ request: ConfirmShoppingOrderRequest, for handoff: ShoppingHandoff) async throws
        -> ConfirmShoppingOrderResponse
    {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let request = Self.sparingPutAwayStillSaving(request, handoffID: handoff.id, pending: pendingPrepAnswers)
        let response: ConfirmShoppingOrderResponse
        do {
            response = try await sendConfirmation(request, handoffID: handoff.id, api: api, householdID: householdID)
        } catch let error as APIError where error.status == 409 {
            Self.logger.notice("Order confirmation conflicted; retrying once")
            response = try await sendConfirmation(request, handoffID: handoff.id, api: api, householdID: householdID)
        }
        Self.logger.info("Order confirmed: \(response.purchases.count, privacy: .public) lines")
        guard started == scope else { return response }

        markCheckedOff(response.purchases.map(\.ingredientKey), week: response.handoff.week, householdID: householdID)
        let updated = response.handoff
        if let index = weekHandoffs.firstIndex(where: { $0.id == updated.id }) {
            weekHandoffs[index] = updated
        }
        if openHandoff?.id == updated.id {
            openHandoff = updated.status == .open ? updated : nil
        }
        if confirmationPrompt?.id == updated.id {
            confirmationPrompt = nil
        }
        if linkProgress?.handoff.id == updated.id {
            linkProgress = nil
        }
        await onPantryChanged?()
        if updated.week == week.description {
            await loadProposal(clearing: false)
            if costWeek == week {
                await loadWeekCost()
            }
        }
        return response
    }

    /// The confirm request, minus "skip the rest" while an item of this order put away on the
    /// checklist is still saving: the API doesn't know it's put away yet, so it would mark it
    /// not ordered, which takes it off the checklist and refuses the save. The lines left
    /// unchecked are then asked about again later, which is the safe side.
    nonisolated static func sparingPutAwayStillSaving(
        _ request: ConfirmShoppingOrderRequest, handoffID: String, pending: [PendingPrepAnswer]
    ) -> ConfirmShoppingOrderRequest {
        guard case .lines(let lines, true) = request,
            pending.contains(where: { $0.status == .done && $0.cardID.hasPrefix(handoffID + ":") })
        else { return request }
        return .lines(lines, skipRest: false)
    }

    private func sendConfirmation(
        _ request: ConfirmShoppingOrderRequest, handoffID: String, api: ShoppingAPI, householdID: String
    ) async throws -> ConfirmShoppingOrderResponse {
        try await session.authorized { token in
            try await api.confirm(householdID: householdID, handoffID: handoffID, request: request, accessToken: token)
        }
    }

    // MARK: - Order reminder

    /// Reads the shown week's order state. Best effort: a failure keeps what's on screen and
    /// is only logged, because a missing banner isn't worth an error over the week's list.
    func refreshOrderReminder() async {
        guard let api, let householdID else { return }
        let started = scope
        let week = week
        do {
            let reminder = try await session.authorized { token in
                try await api.orderReminder(householdID: householdID, week: week, accessToken: token)
            }
            guard started == scope, week == self.week else { return }
            orderReminder = reminder
        } catch is CancellationError {
            return
        } catch {
            Self.logger.notice("Order reminder failed: \(Self.describe(error), privacy: .public)")
        }
    }

    /// Marks the shown week's groceries ordered, or takes that back. This is the only thing
    /// that silences the reminder: opening a Walmart cart link is not proof an order was
    /// placed, so nothing infers it.
    func setWeekOrdered(_ ordered: Bool) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let week = week
        isSettingOrdered = true
        defer {
            if started == scope { isSettingOrdered = false }
        }
        let reminder = try await session.authorized { token in
            try await api.setWeekOrdered(householdID: householdID, week: week, ordered: ordered, accessToken: token)
        }
        guard started == scope, week == self.week else { return }
        orderReminder = reminder
        // Marking also reads the bell's copy of the reminder server-side, so the badge is
        // refreshed here alongside the pantry.
        await onPantryChanged?()
        // Ordering checks out the Walmart cart, so the API closes the week's hand-off and the
        // next send starts fresh; taking the mark back reopens it. The match shows either.
        linkProgress = nil
        linkNotice = nil
        if isConfigured, proposal != nil {
            await loadProposal(clearing: false)
        }
    }

    // MARK: - Prices and week cost

    /// The shown week's handed-off lines that could carry a price: every line not marked
    /// "not ordered", in handoff then aisle order.
    var priceableLines: [PriceableLine] {
        weekHandoffs.reversed().flatMap { handoff in
            handoff.lines.filter { $0.confirmation?.status != .skipped }.map {
                PriceableLine(handoffID: handoff.id, line: $0)
            }
        }
    }

    /// Loads the shown week's handoffs and cost. Best effort: a failure keeps what's shown,
    /// and an API without the cost endpoints (`404`) hides the card instead of failing.
    func loadWeekCost() async {
        guard let api, let householdID else { return }
        let started = scope
        let week = week
        costWeek = week
        if weekCost == nil {
            costPhase = .loading
        }
        do {
            let handoffs = try await session.authorized { token in
                try await api.handoffs(householdID: householdID, week: week, accessToken: token)
            }
            guard started == scope, week == self.week else { return }
            weekHandoffs = handoffs
            let cost = try await session.authorized { token in
                try await api.weekCost(householdID: householdID, week: week, accessToken: token)
            }
            guard started == scope, week == self.week else { return }
            weekCost = cost
            isCostAvailable = true
            isCostLocked = false
            costPhase = .loaded
        } catch  where PlusStore.isPlusRequired(error) {
            guard started == scope, week == self.week else { return }
            weekCost = nil
            isCostLocked = true
            costPhase = .loaded
        } catch let error as APIError where error.status == 404 {
            guard started == scope, week == self.week else { return }
            Self.logger.info("Week cost isn’t available on this API yet")
            weekCost = nil
            isCostAvailable = false
            costPhase = .loaded
        } catch is CancellationError {
            if started == scope, costPhase == .loading { costPhase = .idle }
        } catch {
            guard started == scope, week == self.week else { return }
            Self.logger.notice("Week cost load failed: \(Self.describe(error), privacy: .public)")
            costPhase = weekCost == nil ? .failed(Self.message(for: error)) : .loaded
        }
    }

    /// Sets the shown week's order total with fees, tax, and tip, or clears it with `nil`.
    func setOrderTotal(_ cents: Int?) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let week = week
        isSavingSpend = true
        defer {
            if started == scope { isSavingSpend = false }
        }
        let cost = try await session.authorized { token in
            try await api.setWeekSpend(householdID: householdID, week: week, orderTotalCents: cents, accessToken: token)
        }
        guard started == scope, week == self.week else { return }
        Self.logger.info("Week order total saved")
        weekCost = cost
        costWeek = week
        costPhase = .loaded
    }

    /// Saves line prices, one request per handoff, then reads the week's cost again. Saved
    /// products pick up the new per-package prices on the API, so they're reloaded when shown.
    func savePrices(_ prices: [PriceableLine.ID: Int?]) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let byHandoff = Dictionary(grouping: prices, by: \.key.handoffID)
        for (handoffID, entries) in byHandoff.sorted(by: { $0.key < $1.key }) {
            let lines = entries.sorted { $0.key.lineID < $1.key.lineID }.map {
                ShoppingLinePrice(lineID: $0.key.lineID, priceCents: $0.value)
            }
            for chunk in stride(from: 0, to: lines.count, by: ShoppingLimits.maxKeys) {
                let request = ShoppingLinePricesRequest(
                    lines: Array(lines[chunk..<min(chunk + ShoppingLimits.maxKeys, lines.count)]))
                let updated = try await session.authorized { token in
                    try await api.setLinePrices(
                        householdID: householdID, handoffID: handoffID, request: request, accessToken: token)
                }
                guard started == scope else { return }
                replaceHandoff(updated)
            }
        }
        Self.logger.info("Saved \(prices.count, privacy: .public) line prices")
        guard started == scope else { return }
        await loadWeekCost()
        if preferencesPhase == .loaded {
            await loadPreferences()
        }
    }

    /// Recent weeks' savings for the Savings screen.
    func loadSavings(limit: Int = 12) async {
        guard let api, let householdID else { return }
        let started = scope
        if savings == nil {
            savingsPhase = .loading
        }
        do {
            let loaded = try await session.authorized { token in
                try await api.savings(householdID: householdID, limit: limit, accessToken: token)
            }
            guard started == scope else { return }
            savings = loaded
            isCostLocked = false
            savingsPhase = .loaded
        } catch  where PlusStore.isPlusRequired(error) {
            guard started == scope else { return }
            savings = nil
            isCostLocked = true
            savingsPhase = .loaded
        } catch is CancellationError {
            if started == scope, savingsPhase == .loading { savingsPhase = .idle }
        } catch {
            guard started == scope else { return }
            Self.logger.notice("Savings load failed: \(Self.describe(error), privacy: .public)")
            savingsPhase = savings == nil ? .failed(Self.message(for: error)) : .loaded
        }
    }

    private func replaceHandoff(_ updated: ShoppingHandoff) {
        if let index = weekHandoffs.firstIndex(where: { $0.id == updated.id }) {
            weekHandoffs[index] = updated
        }
        if openHandoff?.id == updated.id {
            openHandoff = updated.status == .open ? updated : nil
        }
    }

    private func clearWeekCost() {
        costWeek = nil
        costPhase = .idle
        weekCost = nil
        weekHandoffs = []
        isSavingSpend = false
    }

    // MARK: - Saved products

    func loadPreferences() async {
        guard let api, let householdID else { return }
        let started = scope
        let provider = provider
        if preferencesPhase != .loaded {
            preferencesPhase = .loading
        }
        do {
            let items = try await session.authorized { token in
                try await api.preferences(householdID: householdID, provider: provider, accessToken: token)
            }
            guard started == scope else { return }
            preferences = items
            preferencesRefreshError = nil
            preferencesPhase = .loaded
        } catch is CancellationError {
            if started == scope, preferencesPhase == .loading { preferencesPhase = .idle }
        } catch {
            guard started == scope else { return }
            Self.logger.notice("Saved products load failed: \(Self.describe(error), privacy: .public)")
            let message = Self.message(for: error)
            if preferencesPhase == .loaded {
                preferencesRefreshError = message
            } else {
                preferencesPhase = .failed(message)
            }
        }
    }

    /// Saves the product for a grocery line, then matches the week again.
    @discardableResult
    func savePreference(
        ingredientKey: String, request: ShoppingPreferenceRequest, provider chosenProvider: String? = nil,
        rematch: Bool = true
    ) async throws -> ShoppingPreference {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let provider = chosenProvider ?? provider
        let saved = try await session.authorized { token in
            try await api.savePreference(
                householdID: householdID, provider: provider, ingredientKey: ingredientKey, preference: request,
                accessToken: token)
        }
        guard started == scope else { return saved }
        Self.logger.info("Saved product saved")
        // The old product's check says nothing about the new one.
        productReview?.remove(ingredientKey)
        if preferencesPhase == .loaded {
            preferences = (preferences.filter { $0.ingredientKey != saved.ingredientKey } + [saved]).sorted {
                $0.ingredientName.localizedCaseInsensitiveCompare($1.ingredientName) == .orderedAscending
            }
        }
        if rematch { await loadProposal(clearing: false) }
        return saved
    }

    /// The household has Walmart and Fry's both set up, so Walmart's saved products can start
    /// Fry's.
    var canMatchFromWalmart: Bool {
        canEdit && kroger != nil && settings?.store(for: ShoppingProviderKey.walmart) != nil
            && settings?.store(for: ShoppingProviderKey.kroger) != nil
    }

    /// A page of Fry's products pre-picked from the household's saved Walmart products.
    func krogerSuggestions(after: String?, limit: Int = 12) async throws -> ShoppingMatchSuggestionPage {
        let (api, householdID) = try requireHousehold()
        return try await session.authorized { token in
            try await api.matchSuggestions(
                householdID: householdID, provider: ShoppingProviderKey.kroger, from: ShoppingProviderKey.walmart,
                after: after, limit: limit, accessToken: token)
        }
    }

    /// Every household's store requests, totalled, or `nil` for someone who doesn't run
    /// DinnerOS (the API answers `403`), which hides the report.
    func storeRequestSummary() async throws -> StoreRequestSummary? {
        guard let api else { throw AuthSessionError.notConfigured }
        do {
            return try await session.authorized { token in try await api.storeRequestSummary(accessToken: token) }
        } catch let error as APIError where error.status == 403 || error.status == 404 {
            return nil
        }
    }

    /// Matches the shown week again after products were saved without matching each time.
    func rematch() async {
        await loadProposal(clearing: false)
    }

    /// Flags an ingredient's saved product to pick a different one next time, or clears the flag.
    func setChangeRequest(ingredientKey: String, flagged: Bool, note: String = "") async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let provider = provider
        let saved = try await session.authorized { token in
            try await api.setChangeRequest(
                householdID: householdID, provider: provider, ingredientKey: ingredientKey, flagged: flagged,
                note: note, accessToken: token)
        }
        guard started == scope else { return }
        if let i = preferences.firstIndex(where: { $0.ingredientKey == saved.ingredientKey }) {
            preferences[i] = saved
        }
    }

    /// Whether this member flagged the saved product for an ingredient.
    func isChangeRequested(ingredientKey: String) -> Bool {
        preferences.first { $0.ingredientKey == ingredientKey }?.changeRequested == true
    }

    /// Whether the ingredient has a saved product to flag.
    func hasSavedProduct(ingredientKey: String) -> Bool {
        preferences.contains { $0.ingredientKey == ingredientKey }
    }

    /// Removes a saved product. One someone else already removed (`404`) counts as removed.
    func deletePreference(ingredientKey: String) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let provider = provider
        do {
            try await session.authorized { token in
                try await api.deletePreference(
                    householdID: householdID, provider: provider, ingredientKey: ingredientKey, accessToken: token)
            }
        } catch let error as APIError where error.status == 404 {
            Self.logger.notice("Saved product was already removed")
        }
        guard started == scope else { return }
        preferences.removeAll { $0.ingredientKey == ingredientKey }
        await loadProposal(clearing: false)
    }

    // MARK: - Store requests

    /// Asking for a store needs only membership: it changes nothing the household owns, and
    /// the API counts demand per household.
    var canRequestStore: Bool { householdID != nil }

    /// The catalog with this household's requests folded in, so a row reads "Requested" even
    /// when the response was cached before the request.
    var catalogWithRequests: [ShoppingCatalogItem] {
        let requestedKeys = Set(storeRequests.compactMap(\.key))
        return catalog.map { item in
            guard requestedKeys.contains(item.key), !item.requestedByHousehold else { return item }
            return ShoppingCatalogItem(
                key: item.key, name: item.name, kind: item.kind, status: item.status, aliases: item.aliases,
                note: item.note, requestedByHousehold: true, requests: max(item.requests, 1))
        }
    }

    /// This household's request for a catalog entry, which Undo takes back.
    func storeRequest(forKey key: String) -> ShoppingStoreRequest? {
        storeRequests.first { $0.key == key }
    }

    /// Loads the catalog and this household's requests. A `404` means the API doesn't have
    /// the endpoints yet, which hides the section rather than failing.
    func loadCatalog() async {
        guard let api, let householdID else { return }
        let started = scope
        if catalogPhase != .loaded {
            catalogPhase = .loading
        }
        do {
            let items = try await session.authorized { token in try await api.catalog(accessToken: token) }
            let requests = try await session.authorized { token in
                try await api.storeRequests(householdID: householdID, accessToken: token)
            }
            guard started == scope else { return }
            catalog = items
            storeRequests = requests
            isCatalogAvailable = true
            catalogPhase = .loaded
        } catch let error as APIError where error.status == 404 {
            guard started == scope else { return }
            Self.logger.info("Store catalog isn’t available on this API yet")
            catalog = []
            storeRequests = []
            isCatalogAvailable = false
            catalogPhase = .loaded
        } catch is CancellationError {
            if started == scope, catalogPhase == .loading { catalogPhase = .idle }
        } catch {
            guard started == scope else { return }
            Self.logger.notice("Store catalog load failed: \(Self.describe(error), privacy: .public)")
            catalogPhase = .failed(Self.message(for: error))
        }
    }

    /// Asks for a store. The row shows "Requested" as soon as this returns.
    @discardableResult
    func requestStore(_ request: CreateShoppingStoreRequest) async throws -> ShoppingStoreRequest {
        let (api, householdID) = try requireHousehold()
        let started = scope
        let created = try await session.authorized { token in
            try await api.createStoreRequest(householdID: householdID, request: request, accessToken: token)
        }
        guard started == scope else { return created }
        Self.logger.info("Store requested")
        storeRequests.removeAll { $0.id == created.id }
        storeRequests.append(created)
        applyRequestedCount(forKey: created.key, delta: 1, requested: true)
        return created
    }

    /// Undo: takes a request back. One someone else already removed (`404`) counts as removed.
    func undoStoreRequest(_ request: ShoppingStoreRequest) async throws {
        let (api, householdID) = try requireHousehold()
        let started = scope
        do {
            try await session.authorized { token in
                try await api.deleteStoreRequest(
                    householdID: householdID, requestID: request.id, accessToken: token)
            }
        } catch let error as APIError where error.status == 404 {
            Self.logger.notice("Store request was already taken back")
        }
        guard started == scope else { return }
        storeRequests.removeAll { $0.id == request.id }
        applyRequestedCount(forKey: request.key, delta: -1, requested: false)
    }

    /// Keeps the shown count and flag in step with a request the member just made or undid,
    /// so the row doesn't need the catalog loaded again.
    private func applyRequestedCount(forKey key: String?, delta: Int, requested: Bool) {
        guard let key, let index = catalog.firstIndex(where: { $0.key == key }) else { return }
        let item = catalog[index]
        catalog[index] = ShoppingCatalogItem(
            key: item.key, name: item.name, kind: item.kind, status: item.status, aliases: item.aliases,
            note: item.note, requestedByHousehold: requested, requests: max(item.requests + delta, 0))
    }

    // MARK: - Plan changes

    /// Takes a plan `PlanStore` received, the way `MenuStore.applyPlan` does.
    ///
    /// The match is computed from the week's grocery list, so a serving size changed on the
    /// Menu changes every quantity here — and nothing else would ever ask again: the tab's
    /// `.task` is keyed on the household, and `load()` keeps a proposal it already has. So the
    /// shown week re-matches, and `planRevision` tells the export section to rebuild its list.
    ///
    /// Only a real change costs a request. `planDidChange` fires on every load and every edit
    /// of any week, including plans that are byte-for-byte what we already matched, so the
    /// signature is compared first: what's planned, at what size, cooked which way.
    func planDidChange(_ plan: Plan) async {
        guard plan.householdID == householdID else { return }
        let signature = PlanGrocerySignature(plan)
        let previous = planSignatures[plan.week]
        guard signature != previous else { return }
        planSignatures[plan.week] = signature
        guard plan.week == week.description else { return }
        planRevision += 1
        // The first plan for this week is the one the tab's own load matches anyway.
        guard previous != nil, proposalPhase == .loaded, isConfigured else { return }
        await loadProposal(clearing: false)
    }

    // MARK: - Reset

    /// Forgets everything, for sign-out.
    func reset() {
        clear()
        // Picks made offline belong to the account signing out.
        pendingTrips = []
        savePendingTrips()
        // So do put-away answers still waiting to save.
        prepFlushTask?.cancel()
        prepFlushTask = nil
        prepFlushGeneration += 1
        prepRetryWait?.cancel()
        pendingPrepAnswers = []
        prepSaveProblem = nil
        savePrepAnswers()
        householdID = nil
        userID = nil
        dismissedHandoffIDs = []
        canEdit = false
        canConfirm = false
    }

    private func clear() {
        scope += 1
        proposalGeneration += 1
        setupPhase = .idle
        providers = []
        settings = nil
        connection = nil
        needsSignIn = false
        proposalPhase = .idle
        proposal = nil
        holds = []
        refreshError = nil
        packageOverrides = [:]
        prepGeneration += 1
        serverPrepSession = nil
        isLoadingPrep = false
        isCreatingHandoff = false
        productReview = nil
        isReviewingProducts = false
        isCheckingProducts = false
        checkProgress = nil
        linkProgress = nil
        linkError = nil
        linkNotice = nil
        isResending = false
        openHandoff = nil
        confirmationPrompt = nil
        orderReminder = nil
        isSettingOrdered = false
        preferencesPhase = .idle
        preferences = []
        preferencesRefreshError = nil
        catalogPhase = .idle
        catalog = []
        storeRequests = []
        isCatalogAvailable = true
        planSignatures = [:]
        clearWeekCost()
        isCostLocked = false
        isCostAvailable = true
        savingsPhase = .idle
        savings = nil
    }

    // MARK: - Helpers

    /// Lines checked off on this device's grocery list for `week`, which the match leaves out.
    private func checkedOffKeys(for week: ISOWeek) -> [String]? {
        guard let householdID else { return nil }
        let keys = checks.checkedItems(householdID: householdID, week: week).sorted()
        return keys.isEmpty ? nil : Array(keys.prefix(ShoppingLimits.maxKeys))
    }

    private func markCheckedOff(_ keys: [String], week: String, householdID: String) {
        guard !keys.isEmpty, let week = ISOWeek(week) else { return }
        let checked = checks.checkedItems(householdID: householdID, week: week).union(keys)
        checks.setCheckedItems(checked, householdID: householdID, week: week)
    }

    private func requireHousehold() throws -> (ShoppingAPI, String) {
        guard let api else { throw AuthSessionError.notConfigured }
        guard let householdID else { throw AuthSessionError.signedOut }
        return (api, householdID)
    }

    /// Like `HouseholdStore.message(for:)`, with shopping's meaning of `provider_unavailable`.
    static func message(for error: any Error) -> String {
        if error is StoreConnectError || error is StoreSignInService.SignInError {
            return String(localized: "Couldn’t sign in to the store. Try again.")
        }
        if (error as? APIError)?.code == "provider_unavailable" {
            return String(localized: "This store isn’t available right now. Try again later.")
        }
        return HouseholdStore.message(for: error)
    }

    /// Status and error code only; never tokens, links, or response bodies.
    private static func describe(_ error: any Error) -> String {
        switch error as? APIError {
        case .server(let status, let code, _, let requestID):
            "\(status) \(code) request=\(requestID ?? "-")"
        case .transport(let code):
            "transport \(code.rawValue)"
        case .invalidResponse:
            "invalid response"
        case .decoding(let type):
            "decoding \(type)"
        case nil:
            String(describing: type(of: error))
        }
    }
}

/// A store sign-in that came back without connecting.
enum StoreConnectError: Error {
    case failed
}
