import Foundation
import os

#if canImport(EventKit)
    import EventKit
#endif

/// One reminder to create for a grocery line.
nonisolated struct GroceryReminderDraft: Equatable, Sendable {
    /// For example "2 lb Ground Beef".
    let title: String
    /// The aisle, so the list still says where the item is once Reminders sorts it.
    let notes: String?
}

/// Whether the app may write to Reminders.
nonisolated enum GroceryRemindersAccess: Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

/// The reminders database the export writes to.
///
/// `EventKitRemindersStore` is the real one. Tests inject their own, so they never touch the
/// member's Reminders.
@MainActor
protocol GroceryRemindersStore: AnyObject, Sendable {
    var access: GroceryRemindersAccess { get }
    /// Asks the member, and reports what they chose.
    func requestAccess() async throws -> GroceryRemindersAccess
    /// The titles of the reminder lists that can be added to, in Reminders' order.
    func listTitles() throws -> [String]
    /// The ID of the reminder list titled `title`, or `nil` when there isn't one.
    func listID(titled title: String) throws -> String?
    /// Creates a reminder list and returns its ID.
    func makeList(titled title: String) throws -> String
    /// The titles of the reminders in the list that aren't done yet, so a second send doesn't
    /// add them twice.
    func openTitles(inListWithID id: String) async throws -> Set<String>
    func addReminders(_ drafts: [GroceryReminderDraft], toListWithID id: String) throws
}

/// Why an export couldn't finish.
nonisolated enum GroceryRemindersError: Error, Equatable {
    /// The member said no, or Reminders is restricted. Settings is the only way back.
    case accessDenied
    /// Nothing left to add: every line is checked off.
    case nothingToAdd
}

/// Builds the Reminders export: which list it goes to, and one reminder per unchecked line.
///
/// The titles reuse `GroceryListText.amountText`, so a reminder reads the way the grocery
/// list's own line does.
nonisolated enum GroceryReminderPlan {
    /// The list offered first, made the first time it's picked: one list the member keeps
    /// shopping from, rather than a new list every week.
    static var defaultListName: String { String(localized: "Groceries") }

    /// The lists to offer: Groceries first, whether or not it's there yet, then the member's own
    /// lists in Reminders' order, each once.
    static func listChoices(existing: [String]) -> [String] {
        var seen: Set<String> = []
        return ([defaultListName] + existing).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The list picked to start with: the one used last time when it's still offered, else
    /// Groceries.
    static func initialChoice(in choices: [String], last: String?) -> String {
        if let last, choices.contains(last) { return last }
        return defaultListName
    }

    /// `drafts` without the ones already waiting in the list, compared the way a person reads
    /// them (case and extra spaces aside), so sending the same week twice adds nothing twice.
    static func newDrafts(_ drafts: [GroceryReminderDraft], skipping open: Set<String>) -> [GroceryReminderDraft] {
        let waiting = Set(open.map(comparable))
        var seen: Set<String> = []
        return drafts.filter {
            let key = comparable($0.title)
            return !waiting.contains(key) && seen.insert(key).inserted
        }
    }

    private static func comparable(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The lines still to buy, in the server's aisle order, so Reminders shows them grouped by
    /// aisle without needing sublists.
    static func drafts(for list: GroceryList, checked: Set<String>) -> [GroceryReminderDraft] {
        let layout = GroceryListLayout(list)
        var drafts: [GroceryReminderDraft] = []
        for group in layout.toMake {
            let aisle = String(localized: "Make This Week")
            drafts += group.ingredients.filter { needsBuying($0, checked: checked) }
                .map { draft(for: $0, aisle: aisle) }
        }
        for category in layout.categories {
            drafts += category.items.filter { needsBuying($0, checked: checked) }
                .map { draft(for: $0, aisle: category.title) }
        }
        return drafts
    }

    /// Whether a line belongs in Reminders: not checked off, and not one the pantry already
    /// has.
    ///
    /// A reminder is an instruction to buy something, and it carries no status of its own, so
    /// an `inPantry` or `fromFreezer` line would read as "buy this" even though the list says
    /// otherwise. A `pantryHint` is only the recipe's guess that it's a staple the household
    /// keeps, so it stays.
    private static func needsBuying(_ item: GroceryItem, checked: Set<String>) -> Bool {
        item.status.needsBuying && !checked.contains(item.ingredientKey)
    }

    private static func draft(for item: GroceryItem, aisle: String) -> GroceryReminderDraft {
        let amount = GroceryListText.amountText(for: item)
        let title = amount.map { "\($0) \(item.name)" } ?? item.name
        return GroceryReminderDraft(title: title, notes: aisle)
    }
}

/// Sends a week's grocery list to Reminders.
nonisolated struct GroceryRemindersExport: Sendable {
    let store: any GroceryRemindersStore

    private static let logger = Logger(subsystem: "DinnerOS", category: "grocery-export")

    /// Asks for access when it hasn't been asked for yet.
    @MainActor
    func requestAccess() async throws -> GroceryRemindersAccess {
        guard store.access != .granted else { return .granted }
        return try await store.requestAccess()
    }

    /// The lists to offer, Groceries first. Needs access.
    @MainActor
    func listChoices() throws -> [String] {
        guard store.access == .granted else { throw GroceryRemindersError.accessDenied }
        return GroceryReminderPlan.listChoices(existing: try store.listTitles())
    }

    /// Adds `drafts` to the list named `name`, creating it when it isn't there, and leaves out
    /// any already waiting in it. Returns how many reminders were added.
    @MainActor
    @discardableResult
    func export(_ drafts: [GroceryReminderDraft], to name: String) async throws -> Int {
        guard !drafts.isEmpty else { throw GroceryRemindersError.nothingToAdd }
        guard try await requestAccess() == .granted else { throw GroceryRemindersError.accessDenied }

        let listID: String
        var fresh = drafts
        if let existing = try store.listID(titled: name) {
            listID = existing
            fresh = GroceryReminderPlan.newDrafts(drafts, skipping: try await store.openTitles(inListWithID: existing))
        } else {
            listID = try store.makeList(titled: name)
            fresh = GroceryReminderPlan.newDrafts(drafts, skipping: [])
        }
        guard !fresh.isEmpty else { return 0 }
        try store.addReminders(fresh, toListWithID: listID)
        Self.logger.info("Exported \(fresh.count, privacy: .public) grocery lines to Reminders")
        return fresh.count
    }
}

#if canImport(EventKit)
    /// The real Reminders database, through EventKit.
    @MainActor
    final class EventKitRemindersStore: GroceryRemindersStore {
        private let eventStore: EKEventStore

        init(eventStore: EKEventStore = EKEventStore()) {
            self.eventStore = eventStore
        }

        var access: GroceryRemindersAccess {
            switch EKEventStore.authorizationStatus(for: .reminder) {
            case .fullAccess: .granted
            case .notDetermined: .notDetermined
            default: .denied
            }
        }

        /// Asks, and answers once the member has. The status is watched as well as the request:
        /// on iPadOS 26.4 the request never returned after Don't Allow, so Send List said nothing
        /// at all (build 124, the iPad simulators).
        func requestAccess() async throws -> GroceryRemindersAccess {
            let answer = AccessAnswer()
            let store = eventStore
            Task {
                do {
                    answer.granted = try await store.requestFullAccessToReminders()
                } catch {
                    answer.failure = error
                }
                answer.done = true
            }
            while !answer.done, access == .notDetermined {
                try await Task.sleep(for: .milliseconds(250))
            }
            if let failure = answer.failure, access == .notDetermined { throw failure }
            if access != .notDetermined { return access }
            return answer.granted ? .granted : .denied
        }

        /// What the request said, read by the loop above. Main actor only.
        private final class AccessAnswer {
            var granted = false
            var failure: (any Error)?
            var done = false
        }

        func listID(titled title: String) throws -> String? {
            eventStore.calendars(for: .reminder)
                .first { $0.title == title && $0.allowsContentModifications }?
                .calendarIdentifier
        }

        func makeList(titled title: String) throws -> String {
            let calendar = EKCalendar(for: .reminder, eventStore: eventStore)
            calendar.title = title
            // A new list needs a writable source; the one new reminders already go to is the
            // member's own choice, so it's the least surprising home for ours.
            guard
                let source = eventStore.defaultCalendarForNewReminders()?.source
                    ?? eventStore.sources.first(where: { $0.sourceType == .local })
            else { throw GroceryRemindersError.accessDenied }
            calendar.source = source
            try eventStore.saveCalendar(calendar, commit: true)
            return calendar.calendarIdentifier
        }

        func listTitles() throws -> [String] {
            eventStore.calendars(for: .reminder).filter(\.allowsContentModifications).map(\.title)
        }

        func openTitles(inListWithID id: String) async throws -> Set<String> {
            guard let calendar = eventStore.calendar(withIdentifier: id) else { return [] }
            let predicate = eventStore.predicateForIncompleteReminders(
                withDueDateStarting: nil, ending: nil, calendars: [calendar])
            // Only the titles cross the callback boundary: `EKReminder` isn't `Sendable`.
            return await withCheckedContinuation { continuation in
                eventStore.fetchReminders(matching: predicate) { reminders in
                    continuation.resume(returning: Set((reminders ?? []).compactMap(\.title)))
                }
            }
        }

        func addReminders(_ drafts: [GroceryReminderDraft], toListWithID id: String) throws {
            guard let calendar = eventStore.calendar(withIdentifier: id) else {
                throw GroceryRemindersError.accessDenied
            }
            // Committed one at a time, in aisle order: reminders saved in a single commit share
            // a creation time, and Reminders then shows them in no particular order.
            for draft in drafts {
                let reminder = EKReminder(eventStore: eventStore)
                reminder.title = draft.title
                reminder.notes = draft.notes
                reminder.calendar = calendar
                try eventStore.save(reminder, commit: true)
            }
        }
    }
#endif

#if DEBUG && canImport(EventKit)
    /// QA only: empties a Reminders list once per launch, so a UI test sends to it from nothing
    /// (`QA_CLEAR_REMINDERS_LIST`, NoStoreListQATests). A simulator keeps its Reminders between
    /// runs, and a list that already has the week's items adds nothing.
    @MainActor
    enum QARemindersReset {
        private static var done = false

        static func clearIfAsked() {
            guard !done, let name = ProcessInfo.processInfo.environment["QA_CLEAR_REMINDERS_LIST"] else { return }
            done = true
            guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return }
            let store = EKEventStore()
            for calendar in store.calendars(for: .reminder)
            where calendar.title == name && calendar.allowsContentModifications {
                try? store.removeCalendar(calendar, commit: true)
            }
        }
    }
#endif
