import Foundation
import Observation
import os

/// One-tap planning from cards and the recipe screen: add with the usual serving size, step
/// servings, move, and remove, each with an undo toast.
///
/// A thin layer over `PlanStore`, which applies every change and tells `MenuStore`, so cards,
/// the recipe screen, and By Day stay in sync.
@Observable
final class MealPlanner {
    /// A short confirmation with an optional undo, shown above the bottom bar.
    struct Toast: Identifiable, Equatable {
        enum Undo: Equatable {
            /// Undoes an add.
            case remove(entryID: String)
            /// Undoes a removal by adding the meal back.
            case restore(NewPlanEntry, customizations: [PlanEntryCustomization])
            /// Undoes Add to List by taking the recipe's items back off the list.
            case removeFromList(itemID: String, householdID: String)
        }

        let id = UUID()
        let message: String
        let week: ISOWeek
        let undo: Undo?
    }

    private(set) var toast: Toast?
    /// Recipes being added.
    private(set) var busyRecipeIDs: Set<String> = []
    /// Entries being changed or removed.
    private(set) var busyEntryIDs: Set<String> = []
    /// Recipes being put on the list (Add to List).
    private(set) var listingRecipeIDs: Set<String> = []
    /// A failed change, for an alert.
    var errorMessage: String?
    /// The household these leftovers belong to.
    private(set) var householdID: String?

    @ObservationIgnored private let plans: PlanStore
    @ObservationIgnored private let library: RecipeLibrary
    @ObservationIgnored private let households: HouseholdStore
    /// Where Add to List writes: the week's added items, queued while offline. Set once the app's
    /// stores exist.
    @ObservationIgnored var usuals: UsualsStore?

    private static let logger = Logger(subsystem: "DinnerOS", category: "planning")

    init(plans: PlanStore, library: RecipeLibrary, households: HouseholdStore) {
        self.plans = plans
        self.library = library
        self.households = households
    }

    /// Whether the role may change plans. Hiding controls is a convenience; the API enforces `plan.edit`.
    var canEdit: Bool {
        households.access?.can(.planEdit) == true
    }

    /// The shown week's entries for a recipe, in the order they were added.
    func entries(recipeID: String) -> [PlanEntry] {
        plans.plan?.entries.filter { $0.recipe.id == recipeID } ?? []
    }

    /// The recipe's serving sizes, from the library's cache when it was loaded before.
    func servingOptions(recipeID: String) async throws -> [Int] {
        try await library.recipe(id: recipeID).servingOptions
    }

    // MARK: - Changes

    /// Adds a recipe to `week` with `servings`, or the household's usual size when `nil`, then
    /// applies `selections` to the new entry. Returns the entry, or `nil` after a failure.
    @discardableResult
    func add(
        recipeID: String, name: String, to week: ISOWeek, day: PlanDay? = nil, servings: Int? = nil,
        selections: [PlanCustomizationRequest.Selection] = [], showsToast: Bool = true
    ) async -> PlanEntry? {
        guard !busyRecipeIDs.contains(recipeID) else { return nil }
        busyRecipeIDs.insert(recipeID)
        defer { busyRecipeIDs.remove(recipeID) }
        do {
            let size: Int
            if let servings {
                size = servings
            } else {
                let recipe = try await library.recipe(id: recipeID)
                guard
                    let preferred = recipe.preferredServings(
                        householdDefault: households.current?.household.defaultServings)
                else {
                    errorMessage = String(localized: "\(name) has no serving sizes, so it can’t be planned.")
                    return nil
                }
                size = preferred
            }
            let entry = try await plans.addEntry(NewPlanEntry(recipeID: recipeID, day: day, servings: size), to: week)
            if !selections.isEmpty, week == plans.week {
                do {
                    try await plans.setCustomization(entryID: entry.id, selections: selections)
                } catch is CancellationError {
                } catch {
                    errorMessage = String(
                        localized:
                            "\(name) was added, but its changes weren’t saved. \(HouseholdStore.message(for: error))")
                }
            }
            if showsToast {
                toast = Toast(
                    message: String(localized: "Added \(name)"), week: week, undo: .remove(entryID: entry.id))
            }
            return entry
        } catch is CancellationError {
            return nil
        } catch {
            report(error)
            return nil
        }
    }

    /// Removes an entry from the shown week, with undo.
    func remove(_ entry: PlanEntry) async {
        guard !busyEntryIDs.contains(entry.id) else { return }
        busyEntryIDs.insert(entry.id)
        defer { busyEntryIDs.remove(entry.id) }
        let week = plans.week
        do {
            try await plans.deleteEntry(id: entry.id)
            let restore = NewPlanEntry(
                recipeID: entry.recipe.id, day: entry.day, servings: entry.servings, note: entry.note)
            toast = Toast(
                message: String(localized: "Removed \(entry.recipe.name)"), week: week,
                undo: .restore(restore, customizations: entry.customizations))
        } catch is CancellationError {
            return
        } catch {
            report(error)
        }
    }

    /// Moves servings to the next supported size up or down. Going below the smallest size
    /// removes the meal, with undo.
    func changeServings(_ entry: PlanEntry, by delta: Int) async {
        guard delta != 0, !busyEntryIDs.contains(entry.id) else { return }
        let options: [Int]
        do {
            options = try await servingOptions(recipeID: entry.recipe.id)
        } catch is CancellationError {
            return
        } catch {
            report(error)
            return
        }
        guard let next = ServingSizes.step(from: entry.servings, options: options, by: delta) else {
            if delta < 0 {
                await remove(entry)
            }
            return
        }
        busyEntryIDs.insert(entry.id)
        defer { busyEntryIDs.remove(entry.id) }
        do {
            try await plans.updateEntry(id: entry.id, changes: PlanEntryChanges(servings: next))
        } catch is CancellationError {
            return
        } catch {
            report(error)
        }
    }

    /// Moves an entry to `day`, or unschedules it when `day` is `nil`.
    func move(_ entry: PlanEntry, to day: PlanDay?) async {
        guard !busyEntryIDs.contains(entry.id) else { return }
        busyEntryIDs.insert(entry.id)
        defer { busyEntryIDs.remove(entry.id) }
        do {
            try await plans.moveEntry(id: entry.id, to: day)
        } catch is CancellationError {
            return
        } catch {
            report(error)
        }
    }

    /// The weeks a meal in the shown week can move to: this week through three weeks out,
    /// never a week that's over and never its own week.
    var weeksToMoveTo: [ISOWeek] {
        let current = plans.currentWeek
        return (0..<4).map { current.adding(weeks: $0) }.filter { $0 != plans.week }
    }

    /// Whether `entry` can move to another week: a meal not yet cooked in a draft week, past
    /// weeks included, since the meal that didn't get made is usually last week's.
    func canMoveToAnotherWeek(_ entry: PlanEntry, isCooked: Bool) -> Bool {
        canEdit && plans.isDraft && !isCooked && plans.plan?.entries.contains { $0.id == entry.id } == true
    }

    /// Moves a meal from the shown week to `week`, with a toast saying where it went.
    func move(_ entry: PlanEntry, toWeek week: ISOWeek) async {
        guard !busyEntryIDs.contains(entry.id) else { return }
        busyEntryIDs.insert(entry.id)
        defer { busyEntryIDs.remove(entry.id) }
        do {
            let moved = try await plans.moveEntry(id: entry.id, toWeek: week)
            let name =
                MenuFormat.relativeWeekName(week, current: plans.currentWeek)
                ?? week.rangeLabel(weekStartsOn: plans.weekStartsOn)
            toast = Toast(
                message: moved.day == nil
                    ? String(localized: "Moved to \(name). Pick a day there.")
                    : String(localized: "Moved to \(name)"),
                week: week, undo: nil)
        } catch is CancellationError {
            return
        } catch {
            report(error)
        }
    }

    // MARK: - Add to List

    /// Add to List: puts a recipe's ingredients on `week`'s grocery list without planning the
    /// meal (decision 769), for households that shop from their own list. An ingredient already
    /// on the list merges into its line. Offline, it's saved and sent when the app is back online.
    /// A recipe already planned that week is on the list already, so nothing is added twice.
    func addToList(recipeID: String, name: String, servings: Int?, week: ISOWeek) async {
        guard let usuals, let householdID = households.current?.household.id,
            !listingRecipeIDs.contains(recipeID)
        else { return }
        if week == plans.week, !entries(recipeID: recipeID).isEmpty {
            Self.logger.notice("Add to List: already planned")
            toast = Toast(message: AddToListText.alreadyPlanned(name), week: week, undo: nil)
            return
        }
        listingRecipeIDs.insert(recipeID)
        defer { listingRecipeIDs.remove(recipeID) }
        // Without a size on screen, the household's usual one: the API lists the recipe at its
        // nearest size at or above it, as Add to Week picks. Nothing is fetched first, so the
        // list changes at once (build 124: a card waited on the recipe's details).
        let size = servings ?? households.current?.household.defaultServings
        Self.logger.notice("Add to List: sending")
        do {
            switch try await usuals.addRecipe(
                id: recipeID, name: name, servings: size, week: week, householdID: householdID)
            {
            case .added(let items):
                Self.logger.notice("Add to List: added")
                toast = Toast(
                    message: AddToListText.added(name), week: week,
                    undo: items.first.map { .removeFromList(itemID: $0.id, householdID: householdID) })
            case .queued:
                Self.logger.notice("Add to List: queued")
                toast = Toast(message: AddToListText.queued(name), week: week, undo: nil)
            }
        } catch is CancellationError {
            return
        } catch {
            report(error)
        }
    }

    // MARK: - Toast

    /// Reverses the change the toast describes.
    func undo() async {
        guard let toast, let undo = toast.undo else { return }
        self.toast = nil
        do {
            switch undo {
            case .remove(let entryID):
                guard toast.week == plans.week else { return }
                try await plans.deleteEntry(id: entryID)
            case .removeFromList(let itemID, let householdID):
                try await usuals?.remove(itemID: itemID, week: toast.week, householdID: householdID)
            case .restore(let entry, let customizations):
                let restored = try await plans.addEntry(entry, to: toast.week)
                if !customizations.isEmpty, toast.week == plans.week {
                    try await plans.setCustomization(
                        entryID: restored.id,
                        selections: customizations.map {
                            PlanCustomizationRequest.Selection(ingredientKey: $0.ingredientKey, choiceID: $0.choiceID)
                        })
                }
            }
        } catch is CancellationError {
            return
        } catch {
            report(error)
        }
    }

    /// Reports a failed change. A `403` means the role changed elsewhere, so the household
    /// reloads and the controls this class hides match it again, rather than every tap failing
    /// until the next launch.
    private func report(_ error: any Error) {
        errorMessage = HouseholdStore.message(for: error)
        if (error as? APIError)?.status == 403 {
            Task { await households.load() }
        }
    }

    /// Shows a short confirmation with no undo, for a change made elsewhere (a suggestion's Add).
    func confirm(_ message: String, week: ISOWeek) {
        toast = Toast(message: message, week: week, undo: nil)
    }

    /// Hides the toast when it's still `id`, so a newer one isn't dismissed early.
    func dismissToast(_ id: UUID) {
        if toast?.id == id {
            toast = nil
        }
    }

    /// Scopes the planner to `householdID`, forgetting another household's leftovers.
    ///
    /// The toast and its undo name a plan entry of the household they were made in, so neither
    /// may survive a switch: `RootView` resets the planner only at sign-out, which the same
    /// user changing households never reaches.
    func activate(householdID: String) {
        guard householdID != self.householdID else { return }
        clear()
        self.householdID = householdID
    }

    /// Forgets everything, for sign-out.
    func reset() {
        clear()
        householdID = nil
    }

    private func clear() {
        if toast != nil { Self.logger.notice("Toast cleared with the planner") }
        toast = nil
        busyRecipeIDs = []
        busyEntryIDs = []
        listingRecipeIDs = []
        errorMessage = nil
    }
}

/// What Add to List says, short and plain.
nonisolated enum AddToListText {
    static func added(_ name: String) -> String {
        String(localized: "Added \(name) to your list")
    }

    static func queued(_ name: String) -> String {
        String(localized: "Saved. \(name) goes on your list when you’re back online.")
    }

    static func alreadyPlanned(_ name: String) -> String {
        String(localized: "\(name) is already on this week’s list.")
    }
}
