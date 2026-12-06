import Foundation
import Observation
import os

/// The current household's Autopilot: its taste profile and choices, and the shown week's
/// context and proposal.
///
/// Main-actor state that lives as long as the app, like `PlanStore`. A proposal stays apart
/// from the plan until it's accepted; accepting hands the returned plan to `planDidChange`.
/// Every swap, accept, and dismiss sends the proposal's `version`. When another member
/// changed the proposal first (`409 proposal_changed` or `proposal_not_pending`, or `404`),
/// the store reloads it and sets `notice` instead of failing.
@Observable
final class AutopilotStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        /// The profile or vocabulary failed to load, so there's nothing to show.
        case failed(String)
    }

    private(set) var householdID: String?
    /// The profile and vocabulary.
    private(set) var phase: Phase = .idle
    private(set) var profile: AutopilotProfile?
    private(set) var vocabulary: AutopilotVocabulary?
    /// Set when a reload failed while the profile stayed on screen, as in every other store.
    /// Without it a failed pull to refresh looked exactly like one that worked.
    private(set) var refreshError: String?

    /// The week `proposal` and `context` belong to.
    private(set) var week: ISOWeek?
    /// The week's latest proposal, whatever its status; `nil` when it has none.
    private(set) var proposal: AutopilotProposal?
    private(set) var context: AutopilotWeekContext?
    private(set) var isLoadingWeek = false
    /// Set when the week's proposal or context failed to load.
    private(set) var weekError: String?
    /// Slots the member switched off, sent as `excludeSlotIds` when accepting.
    private(set) var excludedSlotIDs: Set<String> = []
    /// The slots' pairings the member has checked, sent as `pairingIds` when accepting. It
    /// starts at the proposal's own `included` ones (the household's `always` rules).
    private(set) var chosenPairingIDs: Set<String> = []
    private(set) var swappingSlotIDs: Set<String> = []
    private(set) var isGenerating = false
    /// Changes in flight.
    private(set) var pendingChanges = 0
    /// A short explanation to show once, such as why the suggestions just reloaded.
    var notice: String?
    /// The pantry items picked to use up in `useIngredientsWeek`.
    private(set) var useIngredients: AutopilotUseIngredients = .empty
    /// The week `useIngredients` belongs to; `nil` until loaded.
    private(set) var useIngredientsWeek: ISOWeek?

    var isSaving: Bool { pendingChanges > 0 }
    var isConfigured: Bool { profile?.configured == true }
    var limits: AutopilotLimits { vocabulary?.limits ?? .defaults }

    /// The shown week's proposal while it can still be swapped, accepted, or dismissed, from
    /// today on: a day that's already gone is never offered.
    var pendingProposal: AutopilotProposal? {
        guard let proposal, proposal.isPending else { return nil }
        return proposal.upcoming(today: AutopilotProposal.dayKey(now(), in: timeZone()))
    }

    /// The household's time zone, which decides when a day is gone.
    @ObservationIgnored var timeZone: () -> TimeZone = { .autoupdatingCurrent }
    @ObservationIgnored var now: () -> Date = { Date() }

    /// The slots accepting would add.
    var includedSlots: [AutopilotSlot] {
        pendingProposal?.slots.filter { !excludedSlotIDs.contains($0.id) } ?? []
    }

    /// Receives the plan an accepted proposal returns.
    @ObservationIgnored var planDidChange: ((Plan) -> Void)?
    /// Calendar and weather signals derived on the device for a week, sent with generate.
    /// Never prompts; `nil` or an empty result plans without them.
    @ObservationIgnored var deviceSignals: ((ISOWeek) async -> AutopilotDeviceSignals?)?

    @ObservationIgnored private let session: AuthSession
    @ObservationIgnored private let api: AutopilotAPI?
    @ObservationIgnored private let prompts: any AutopilotPromptStorage
    /// Incremented whenever the shown state is replaced, so a slow response for an old
    /// household or week can't overwrite newer state.
    @ObservationIgnored private var profileGeneration = 0
    @ObservationIgnored private var proposalGeneration = 0
    @ObservationIgnored private var contextGeneration = 0
    @ObservationIgnored private var useIngredientsGeneration = 0

    private static let logger = Logger(subsystem: "DinnerOS", category: "autopilot")

    init(session: AuthSession, api: AutopilotAPI?, prompts: any AutopilotPromptStorage) {
        self.session = session
        self.api = api
        self.prompts = prompts
    }

    /// A store frozen with the given state, for SwiftUI previews. It has no network access.
    static func preview(
        session: AuthSession, profile: AutopilotProfile?, vocabulary: AutopilotVocabulary?,
        proposal: AutopilotProposal? = nil, context: AutopilotWeekContext? = nil
    ) -> AutopilotStore {
        let store = AutopilotStore(session: session, api: nil, prompts: InMemoryAutopilotPrompts())
        store.householdID = profile?.householdID ?? "household-preview"
        store.profile = profile
        store.vocabulary = vocabulary
        store.phase = profile == nil ? .idle : .loaded
        store.proposal = proposal
        store.context = context
        store.week = (proposal?.week ?? context?.week).flatMap { ISOWeek($0) }
        return store
    }

    // MARK: - Profile

    /// Shows `householdID`'s Autopilot. Loads the profile and vocabulary unless they're
    /// already loaded or loading for that household.
    func activate(householdID: String) async {
        let switched = prepare(householdID: householdID)
        guard switched || phase == .idle || (phase != .loading && profile == nil) else { return }
        await loadProfile()
    }

    func reloadProfile() async {
        await loadProfile()
    }

    private func loadProfile() async {
        guard let api, let householdID else { return }
        profileGeneration += 1
        let started = profileGeneration
        if profile == nil || vocabulary == nil {
            phase = .loading
        }
        do {
            async let loadedProfile = session.authorized { token in
                try await api.profile(householdID: householdID, accessToken: token)
            }
            async let loadedVocabulary = session.authorized { token in
                try await api.vocabulary(householdID: householdID, accessToken: token)
            }
            let (profile, vocabulary) = try await (loadedProfile, loadedVocabulary)
            guard started == profileGeneration else { return }
            self.profile = profile
            self.vocabulary = vocabulary
            refreshError = nil
            phase = .loaded
        } catch is CancellationError {
            if started == profileGeneration, phase == .loading { phase = .idle }
        } catch {
            guard started == profileGeneration else { return }
            Self.logger.notice("Autopilot profile load failed: \(Self.describe(error), privacy: .public)")
            let message = HouseholdStore.message(for: error)
            if phase == .loaded {
                refreshError = message
            } else {
                phase = .failed(message)
            }
        }
    }

    /// Whether to offer onboarding without being asked: the profile isn't configured, and
    /// this user hasn't been offered it for this household on this device.
    var shouldOfferOnboarding: Bool {
        guard
            let profile, !profile.configured, let householdID, let userID = session.currentUser?.id
        else { return false }
        return !prompts.hasPromptedOnboarding(userID: userID, householdID: householdID)
    }

    /// Records that onboarding was offered, so it isn't offered again automatically.
    func markOnboardingOffered() {
        guard let householdID, let userID = session.currentUser?.id else { return }
        prompts.setPromptedOnboarding(userID: userID, householdID: householdID)
    }

    /// Saves every section at once (onboarding).
    func saveProfile(_ settings: AutopilotSettings) async throws {
        let saved = try await mutate { api, householdID, token in
            try await api.replaceProfile(householdID: householdID, settings: settings, accessToken: token)
        }
        applyProfile(saved)
        Self.logger.info("Autopilot profile saved")
    }

    /// Saves `sections` from `settings`, each whole. Weekday rules can only use equipment
    /// the household has, so saving equipment also saves rules that changed with it.
    func saveSections(_ sections: Set<AutopilotSection>, from settings: AutopilotSettings) async throws {
        var sections = sections
        if sections.contains(.equipment), let profile, profile.weekdayRules != settings.weekdayRules {
            sections.insert(.weekdayRules)
        }
        guard !sections.isEmpty else { return }
        let update = AutopilotProfileUpdate(settings: settings, sections: sections)
        let saved = try await mutate { api, householdID, token in
            try await api.updateProfile(householdID: householdID, update: update, accessToken: token)
        }
        applyProfile(saved)
        Self.logger.info("Autopilot sections saved: \(sections.map(\.rawValue).sorted(), privacy: .public)")
    }

    /// Shows a profile another change returned, such as a learned pairing kept as a rule.
    func present(_ updated: AutopilotProfile) {
        applyProfile(updated)
    }

    private func applyProfile(_ saved: AutopilotProfile) {
        guard saved.householdID == householdID else { return }
        profileGeneration += 1
        profile = saved
        if vocabulary != nil {
            refreshError = nil
            phase = .loaded
        }
    }

    /// Preference changes, newest first. Not stored.
    func history(limit: Int = 50) async throws -> [AutopilotHistoryItem] {
        guard let api, let householdID else { throw AuthSessionError.notConfigured }
        return try await session.authorized { token in
            try await api.history(householdID: householdID, limit: limit, accessToken: token)
        }
    }

    /// What Autopilot learned from feedback. Not stored.
    func learning() async throws -> AutopilotLearning {
        guard let api, let householdID else { throw AuthSessionError.notConfigured }
        return try await session.authorized { token in
            try await api.learning(householdID: householdID, accessToken: token)
        }
    }

    /// Clears what Autopilot learned and returns the (empty) result.
    func resetLearning() async throws -> AutopilotLearning {
        guard let api, let householdID else { throw AuthSessionError.notConfigured }
        return try await session.authorized { token in
            try await api.resetLearning(householdID: householdID, accessToken: token)
        }
    }

    // MARK: - Recipe attributes

    /// What Autopilot derives from a recipe. Not stored.
    func attributes(recipeID: String) async throws -> AutopilotRecipeAttributes {
        guard let api, let householdID else { throw AuthSessionError.notConfigured }
        return try await session.authorized { token in
            try await api.attributes(householdID: householdID, recipeID: recipeID, accessToken: token)
        }
    }

    /// Overrides whether a recipe suits `method`, or returns it to automatic.
    func setMethod(
        _ method: String, to setting: AutopilotMethodSetting, recipeID: String
    ) async throws -> AutopilotRecipeAttributes {
        let methods: [String: Bool?] = [method: setting.overrideValue]
        return try await mutate { api, householdID, token in
            try await api.setOverride(
                householdID: householdID, recipeID: recipeID, methods: methods, accessToken: token)
        }
    }

    // MARK: - Week

    /// Shows `week`'s context and proposal for `householdID`, loading them.
    func showWeek(_ newWeek: ISOWeek, householdID: String) async {
        prepare(householdID: householdID)
        if newWeek != week {
            resetWeek(to: newWeek)
        }
        await loadWeek()
    }

    /// Pull to refresh.
    func reloadWeek() async {
        await loadWeek()
    }

    private func loadWeek() async {
        guard let week, api != nil else { return }
        isLoadingWeek = true
        // Cleared here so Try Again drops the old message, and only a new failure sets it again.
        weekError = nil
        async let proposal: Void = loadProposal(week: week)
        async let context: Void = loadContext(week: week)
        _ = await (proposal, context)
        if week == self.week {
            isLoadingWeek = false
        }
    }

    private func loadProposal(week target: ISOWeek) async {
        guard let api, let householdID else { return }
        proposalGeneration += 1
        let started = proposalGeneration
        do {
            let loaded = try await session.authorized { token in
                try await api.proposal(householdID: householdID, week: target, accessToken: token)
            }
            guard started == proposalGeneration else { return }
            apply(loaded)
        } catch let error as APIError where error.status == 404 {
            guard started == proposalGeneration, target == week else { return }
            proposal = nil
            excludedSlotIDs = []
        } catch is CancellationError {
            return
        } catch {
            guard started == proposalGeneration, target == week else { return }
            Self.logger.notice("Autopilot proposal load failed: \(Self.describe(error), privacy: .public)")
            weekError = HouseholdStore.message(for: error)
        }
    }

    private func loadContext(week target: ISOWeek) async {
        _ = try? await refreshContext(week: target)
    }

    /// Loads a week's context for editing, and shows it when it's the shown week.
    @discardableResult
    func refreshContext(week target: ISOWeek) async throws -> AutopilotWeekContext {
        guard let api, let householdID else { throw AuthSessionError.notConfigured }
        contextGeneration += 1
        let started = contextGeneration
        do {
            let loaded = try await session.authorized { token in
                try await api.weekContext(householdID: householdID, week: target, accessToken: token)
            }
            if started == contextGeneration, target == week, loaded.householdID == self.householdID {
                context = loaded
            }
            return loaded
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if started == contextGeneration, target == week {
                Self.logger.notice("Autopilot context load failed: \(Self.describe(error), privacy: .public)")
                weekError = HouseholdStore.message(for: error)
            }
            throw error
        }
    }

    /// Replaces the week's context.
    func saveContext(_ draft: AutopilotWeekContextDraft, week target: ISOWeek) async throws {
        let saved = try await mutate { api, householdID, token in
            try await api.saveWeekContext(householdID: householdID, week: target, draft: draft, accessToken: token)
        }
        if target == week, saved.householdID == householdID {
            contextGeneration += 1
            context = saved
        }
        Self.logger.info("Autopilot week context saved")
    }

    /// Clears the week's context.
    func clearContext(week target: ISOWeek) async throws {
        try await mutate { api, householdID, token in
            try await api.clearWeekContext(householdID: householdID, week: target, accessToken: token)
        }
        if target == week {
            await loadContext(week: target)
        }
        Self.logger.info("Autopilot week context cleared")
    }

    // MARK: - Ingredients to use up

    /// The picks for `target`, when they're loaded for it.
    func useIngredients(for target: ISOWeek) -> AutopilotUseIngredients {
        useIngredientsWeek == target ? useIngredients : .empty
    }

    /// Loads the week's picks. A failure keeps what's shown (offline, the saved answer stands
    /// in); a server without the route (`404`) has none.
    func loadUseIngredients(week target: ISOWeek) async {
        guard let api, let householdID else { return }
        useIngredientsGeneration += 1
        let started = useIngredientsGeneration
        do {
            let loaded = try await session.authorized { token in
                try await api.useIngredients(householdID: householdID, week: target, accessToken: token)
            }
            guard started == useIngredientsGeneration, householdID == self.householdID else { return }
            showUseIngredients(loaded, week: target)
        } catch let error as APIError where error.status == 404 {
            guard started == useIngredientsGeneration, householdID == self.householdID else { return }
            showUseIngredients(.empty, week: target)
        } catch {
            if !(error is CancellationError) {
                Self.logger.notice("Use-up picks load failed: \(Self.describe(error), privacy: .public)")
            }
        }
    }

    /// Saves the week's picks; an empty list clears them.
    func saveUseIngredients(_ pantryItemIDs: [String], week target: ISOWeek) async throws {
        let ids = Array(pantryItemIDs.prefix(AutopilotUseIngredients.maxItems))
        let saved = try await mutate { api, householdID, token in
            try await api.saveUseIngredients(
                householdID: householdID, week: target, pantryItemIDs: ids, accessToken: token)
        }
        showUseIngredients(saved, week: target)
        Self.logger.info("Use-up picks saved: \(saved.items.count, privacy: .public)")
    }

    /// Clears the week's picks.
    func clearUseIngredients(week target: ISOWeek) async throws {
        try await mutate { api, householdID, token in
            try await api.clearUseIngredients(householdID: householdID, week: target, accessToken: token)
        }
        showUseIngredients(.empty, week: target)
        Self.logger.info("Use-up picks cleared")
    }

    /// Saves the picks, then suggests the week again with them.
    func useIngredientsAndSuggest(_ pantryItemIDs: [String], week target: ISOWeek) async throws {
        try await saveUseIngredients(pantryItemIDs, week: target)
        try await generate(week: target)
    }

    /// Clears the picks, then suggests the week again without them.
    func clearUseIngredientsAndSuggest(week target: ISOWeek) async throws {
        try await clearUseIngredients(week: target)
        try await generate(week: target)
    }

    private func showUseIngredients(_ picks: AutopilotUseIngredients, week target: ISOWeek) {
        useIngredientsGeneration += 1
        useIngredientsWeek = target
        useIngredients = picks
    }

    // MARK: - Proposals

    /// Called when planning a week needs DinnerOS Plus and someone asked for it.
    @ObservationIgnored var plusRequired: (() -> Void)?

    /// Generates a proposal for `week`, replacing any earlier one, and shows that week.
    /// `prompted` is false for suggestions the app asks for on its own: those never open the
    /// Plus purchase screen.
    func generate(week target: ISOWeek, prompted: Bool = true) async throws {
        if target != week {
            resetWeek(to: target)
        }
        isGenerating = true
        defer { isGenerating = false }
        notice = nil
        let options = AutopilotGenerateRequest(signals: await deviceSignals?(target))
        let generated: AutopilotProposal
        do {
            generated = try await mutate { api, householdID, token in
                try await api.generate(householdID: householdID, week: target, options: options, accessToken: token)
            }
        } catch  where PlusStore.isPlusRequired(error) {
            // The purchase screen says it; no error message on top of it.
            if prompted { plusRequired?() }
            throw CancellationError()
        }
        apply(generated)
        Self.logger.info("Autopilot week generated with \(generated.slots.count, privacy: .public) meals")
    }

    /// Picks the pending suggestions' week again from the top. The server steers away from
    /// the meals it replaces and keeps what's already planned.
    func shuffleWeek() async throws {
        guard let proposal = pendingProposal, let target = ISOWeek(proposal.week) else { return }
        try await generate(week: target)
        Self.logger.info("Autopilot week shuffled")
    }

    /// Switches a slot on or off for accepting.
    func setSlot(_ slotID: String, included: Bool) {
        guard pendingProposal?.slot(id: slotID) != nil else { return }
        if included {
            excludedSlotIDs.remove(slotID)
        } else {
            excludedSlotIDs.insert(slotID)
        }
    }

    /// Switches one of a slot's pairings on or off.
    func setPairing(_ pairingID: String, included: Bool) {
        guard allPairingIDs.contains(pairingID) else { return }
        if included {
            chosenPairingIDs.insert(pairingID)
        } else {
            chosenPairingIDs.remove(pairingID)
        }
    }

    func isPairingChosen(_ pairingID: String) -> Bool {
        chosenPairingIDs.contains(pairingID)
    }

    /// Every pairing on the pending proposal, whatever its slot.
    private var allPairingIDs: Set<String> {
        Set(pendingProposal?.slots.flatMap { $0.pairings.map(\.id) } ?? [])
    }

    /// The pairings accepting would add: the checked ones, on slots that are still included.
    /// Excluding a slot drops its pairings, so they are filtered out here too.
    var chosenPairings: [String] {
        guard let proposal = pendingProposal else { return [] }
        return
            proposal.slots
            .filter { !excludedSlotIDs.contains($0.id) }
            .flatMap { $0.pairings.map(\.id) }
            .filter { chosenPairingIDs.contains($0) }
            .sorted()
    }

    /// Replaces a slot's meal with the next best one.
    func swap(slotID: String) async throws {
        guard pendingProposal?.slot(id: slotID) != nil, !swappingSlotIDs.contains(slotID) else { return }
        swappingSlotIDs.insert(slotID)
        defer { swappingSlotIDs.remove(slotID) }
        let updated = try await changeProposal { api, householdID, week, version, token in
            try await api.swap(
                householdID: householdID, week: week, slotID: slotID, version: version, accessToken: token)
        }
        if let updated {
            apply(updated)
        }
    }

    /// Adds the included slots to the plan. Returns `nil` when another member changed the
    /// proposal first (it reloads, and `notice` says so).
    @discardableResult
    func accept() async throws -> AutopilotAcceptResult? {
        guard let saved = self.proposal, let proposal = pendingProposal else { return nil }
        // A day gone by is left out too, in case the server still has it.
        let excluded = saved.slots.map(\.id).filter { excludedSlotIDs.contains($0) || proposal.slot(id: $0) == nil }
        // Sent explicitly, never left out: the review sheet shows a toggle per pairing, so
        // the checked ones are exactly what to add.
        let pairings = chosenPairings
        let result = try await changeProposal { api, householdID, week, version, token in
            try await api.accept(
                householdID: householdID, week: week, version: version, excludeSlotIDs: excluded,
                pairingIDs: pairings, accessToken: token)
        }
        guard let result else { return nil }
        apply(result.proposal)
        planDidChange?(result.plan)
        Self.logger.info(
            "Autopilot week accepted: \(result.added.count, privacy: .public) added, \(result.skipped.count, privacy: .public) skipped"
        )
        return result
    }

    /// Rejects the pending proposal; the plan doesn't change.
    func dismissProposal() async throws {
        let updated = try await changeProposal { api, householdID, week, version, token in
            try await api.reject(householdID: householdID, week: week, version: version, accessToken: token)
        }
        if let updated {
            apply(updated)
        }
    }

    /// Shows a proposal returned by the API when it's for the shown household and week.
    private func apply(_ updated: AutopilotProposal) {
        guard updated.householdID == householdID, updated.week == week?.description else { return }
        // Drops a load that started before this response.
        proposalGeneration += 1
        let pairingIDs = Set(updated.slots.flatMap { $0.pairings.map(\.id) })
        if updated.id == proposal?.id {
            excludedSlotIDs.formIntersection(updated.slots.map(\.id))
            // A swap replaces a slot's pairings; the member's choices on the ones that
            // remain are kept, and a newly offered `always` pairing starts checked.
            let known = Set(proposal?.slots.flatMap { $0.pairings.map(\.id) } ?? [])
            chosenPairingIDs.formIntersection(pairingIDs)
            chosenPairingIDs.formUnion(
                updated.slots
                    .flatMap(\.pairings)
                    .filter { $0.included && !known.contains($0.id) }
                    .map(\.id))
        } else {
            excludedSlotIDs = []
            chosenPairingIDs = Set(updated.slots.flatMap(\.pairings).filter(\.included).map(\.id))
        }
        proposal = updated
        weekError = nil
    }

    // MARK: - Reset

    /// Forgets everything, for sign-out.
    func reset() {
        clear()
        householdID = nil
    }

    /// Clears state for another household. Returns whether it switched.
    @discardableResult
    private func prepare(householdID: String) -> Bool {
        guard householdID != self.householdID else { return false }
        clear()
        self.householdID = householdID
        return true
    }

    private func clear() {
        profileGeneration += 1
        phase = .idle
        profile = nil
        vocabulary = nil
        refreshError = nil
        week = nil
        resetWeek(to: nil)
    }

    private func resetWeek(to newWeek: ISOWeek?) {
        proposalGeneration += 1
        contextGeneration += 1
        week = newWeek
        proposal = nil
        context = nil
        isLoadingWeek = false
        weekError = nil
        excludedSlotIDs = []
        chosenPairingIDs = []
        swappingSlotIDs = []
        notice = nil
        if useIngredientsWeek != newWeek {
            useIngredientsGeneration += 1
            useIngredientsWeek = nil
            useIngredients = .empty
        }
    }

    // MARK: - Helpers

    private func mutate<Result: Sendable>(
        _ operation: (AutopilotAPI, String, String) async throws -> Result
    ) async throws -> Result {
        guard let api, let householdID else { throw AuthSessionError.notConfigured }
        pendingChanges += 1
        defer { pendingChanges -= 1 }
        do {
            return try await session.authorized { token in try await operation(api, householdID, token) }
        } catch let error as APIError {
            Self.logger.notice("Autopilot change rejected: \(Self.describe(error), privacy: .public)")
            throw error
        }
    }

    /// Runs a change to the pending proposal with its current version. When the proposal
    /// changed underneath (`proposal_changed`, `proposal_not_pending`, or `404`), reloads
    /// it, sets `notice`, and returns `nil`. Other failures are thrown.
    private func changeProposal<Result: Sendable>(
        _ operation: (AutopilotAPI, String, ISOWeek, Int, String) async throws -> Result
    ) async throws -> Result? {
        guard let week, let version = pendingProposal?.version else { return nil }
        do {
            return try await mutate { api, householdID, token in
                try await operation(api, householdID, week, version, token)
            }
        } catch let error as APIError where Self.meansProposalChanged(error) {
            await loadProposal(week: week)
            if week == self.week {
                notice = HouseholdStore.message(for: error)
            }
            return nil
        }
    }

    static func meansProposalChanged(_ error: APIError) -> Bool {
        switch AutopilotConflict(error) {
        case .proposalChanged, .proposalNotPending: true
        default: error.status == 404
        }
    }

    /// Status and error code only; never tokens or response bodies.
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
