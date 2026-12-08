import Foundation
import Testing
import UIKit

@testable import DinnerOS

/// Exporting a week's grocery list: the Reminders drafts, the Reminders write itself, and the
/// share and copy text.
@MainActor
struct GroceryExportTests {
    private let locale = Locale(identifier: "en_US")

    private func list() throws -> GroceryList {
        try JSONCoding.makeDecoder().decode(GroceryList.self, from: PlanFixtures.groceryList)
    }

    private func week() throws -> ISOWeek {
        try #require(ISOWeek("2026-W38"))
    }

    // MARK: A fake Reminders database

    /// Stands in for EventKit, so tests never touch the member's real Reminders.
    @MainActor
    private final class FakeRemindersStore: GroceryRemindersStore {
        var access: GroceryRemindersAccess
        /// What `requestAccess` answers.
        var accessAnswer: GroceryRemindersAccess
        /// Reminders by list name, in the order they were added.
        var lists: [String: [GroceryReminderDraft]] = [:]
        /// The member's lists in Reminders' order.
        var order: [String] = []
        /// Titles in each list that are already done, so they don't count as waiting.
        var done: [String: Set<String>] = [:]
        private(set) var accessRequests = 0
        private(set) var createdLists: [String] = []

        init(access: GroceryRemindersAccess = .notDetermined, answers: GroceryRemindersAccess = .granted) {
            self.access = access
            accessAnswer = answers
        }

        func requestAccess() async throws -> GroceryRemindersAccess {
            accessRequests += 1
            access = accessAnswer
            return accessAnswer
        }

        func listTitles() throws -> [String] { order }

        func listID(titled title: String) throws -> String? {
            lists[title] != nil ? title : nil
        }

        func makeList(titled title: String) throws -> String {
            createdLists.append(title)
            lists[title] = []
            order.append(title)
            return title
        }

        func openTitles(inListWithID id: String) async throws -> Set<String> {
            Set((lists[id] ?? []).map(\.title)).subtracting(done[id] ?? [])
        }

        func addReminders(_ drafts: [GroceryReminderDraft], toListWithID id: String) throws {
            lists[id, default: []] += drafts
        }

        /// A list the member already has.
        func has(_ name: String, _ titles: [String] = []) {
            lists[name] = titles.map { GroceryReminderDraft(title: $0, notes: nil) }
            order.append(name)
        }
    }

    // MARK: Drafts

    @Test func draftsSkipCheckedLinesAndKeepAisleOrderWithAmountsInTheTitle() throws {
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: ["i-salt"])

        // Produce before Spices, the server's aisle order. Salt is checked off, and Black
        // Pepper is already in the pantry, so neither is a reminder to buy.
        #expect(drafts.map(\.title) == ["1 ½ + 8 oz Yellow Onion"])
        #expect(drafts.map(\.notes) == ["Produce"])
    }

    @Test func aLineThePantryAlreadyHasIsNotAReminderToBuy() throws {
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        // Black Pepper is `inPantry`: the screen says "in your pantry" and the shared text
        // says "(in pantry)", so a reminder saying "buy this" would contradict both. Salt is
        // only a `pantryHint` — a guess that it's a staple — so it stays.
        #expect(!drafts.map(\.title).contains { $0.contains("Black Pepper") })
        #expect(drafts.map(\.title) == ["1 ½ + 8 oz Yellow Onion", "Salt"])
    }

    @Test func aLineWithNoAmountIsJustItsName() throws {
        // Salt has no quantity at all, so there's nothing to put in front of the name.
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        #expect(drafts.map(\.title).contains("Salt"))
    }

    @Test func everythingCheckedOffLeavesNothingToAdd() throws {
        let drafts = GroceryReminderPlan.drafts(
            for: try list(), checked: ["i-onion", "i-salt", "i-pepper"])

        #expect(drafts.isEmpty)
    }

    @Test func groceriesIsOfferedFirstThenTheMembersOwnListsOnce() {
        #expect(GroceryReminderPlan.defaultListName == "Groceries")
        #expect(GroceryReminderPlan.listChoices(existing: []) == ["Groceries"])
        #expect(
            GroceryReminderPlan.listChoices(existing: ["Reminders", "Groceries", "Costco", "Reminders", ""])
                == ["Groceries", "Reminders", "Costco"])
    }

    @Test func theListUsedLastIsPickedAgainWhileItsStillThere() {
        let choices = ["Groceries", "Costco"]
        #expect(GroceryReminderPlan.initialChoice(in: choices, last: "Costco") == "Costco")
        #expect(GroceryReminderPlan.initialChoice(in: choices, last: "Gone") == "Groceries")
        #expect(GroceryReminderPlan.initialChoice(in: choices, last: nil) == "Groceries")
    }

    @Test func itemsAlreadyWaitingInTheListAreLeftOutAsAPersonReadsThem() {
        let drafts = [
            GroceryReminderDraft(title: "1 lb Ground Beef", notes: "Meat"),
            GroceryReminderDraft(title: "Salt", notes: "Spices"),
            GroceryReminderDraft(title: "salt", notes: "Spices"),
        ]

        let fresh = GroceryReminderPlan.newDrafts(drafts, skipping: ["1  lb ground beef"])

        #expect(fresh.map(\.title) == ["Salt"])
    }

    // MARK: Writing to Reminders

    @Test func deniedAccessWritesNothingAndSaysSo() async throws {
        let store = FakeRemindersStore(answers: .denied)
        let export = GroceryRemindersExport(store: store)
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        await #expect(throws: GroceryRemindersError.accessDenied) {
            try await export.export(drafts, to: "Groceries")
        }

        #expect(store.accessRequests == 1)
        #expect(store.lists.isEmpty)
    }

    @Test func groceriesIsMadeTheFirstTimeAndFilled() async throws {
        let store = FakeRemindersStore()
        let export = GroceryRemindersExport(store: store)
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: ["i-salt"])

        let count = try await export.export(drafts, to: "Groceries")

        #expect(count == 1)
        #expect(store.createdLists == ["Groceries"])
        #expect(store.lists["Groceries"]?.map(\.title) == ["1 ½ + 8 oz Yellow Onion"])
        #expect(store.lists["Groceries"]?.map(\.notes) == ["Produce"])
    }

    @Test func aListTheMemberHasKeepsItsItemsAndGetsOnlyWhatsNew() async throws {
        let store = FakeRemindersStore(access: .granted)
        store.has("Costco", ["Paper Towels", "Salt"])
        let export = GroceryRemindersExport(store: store)
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        let count = try await export.export(drafts, to: "Costco")

        // Salt is already waiting there; the onion is new. Nothing is removed or made.
        #expect(count == 1)
        #expect(store.createdLists.isEmpty)
        #expect(store.lists["Costco"]?.map(\.title) == ["Paper Towels", "Salt", "1 ½ + 8 oz Yellow Onion"])

        // Sending the same week again adds nothing.
        #expect(try await export.export(drafts, to: "Costco") == 0)
        #expect(store.lists["Costco"]?.count == 3)
    }

    @Test func aDoneReminderDoesntStopTheItemBeingAddedAgain() async throws {
        let store = FakeRemindersStore(access: .granted)
        store.has("Groceries", ["Salt"])
        store.done["Groceries"] = ["Salt"]
        let export = GroceryRemindersExport(store: store)
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        let count = try await export.export(drafts, to: "Groceries")

        // Last week's salt was bought: this week's goes on as something to buy again.
        #expect(count == 2)
    }

    @Test func alreadyGrantedAccessIsNotAskedForAgain() async throws {
        let store = FakeRemindersStore(access: .granted)
        let export = GroceryRemindersExport(store: store)
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        _ = try await export.export(drafts, to: "Groceries")

        #expect(store.accessRequests == 0)
    }

    @Test func anEmptyExportIsRefusedBeforeAccessIsAskedFor() async throws {
        let store = FakeRemindersStore()
        let export = GroceryRemindersExport(store: store)

        await #expect(throws: GroceryRemindersError.nothingToAdd) {
            try await export.export([], to: "Groceries")
        }

        #expect(store.accessRequests == 0)
    }

    @Test func listsAreNotReadWithoutAccess() throws {
        let store = FakeRemindersStore(access: .notDetermined)
        store.has("Costco")
        let export = GroceryRemindersExport(store: store)

        #expect(throws: GroceryRemindersError.accessDenied) {
            try export.listChoices()
        }
    }

    // MARK: Add to Reminders, from the button

    /// A `UserDefaults` suite no other test shares, so no list was used last.
    private func freshDefaults() -> String {
        "GroceryExportTests.\(UUID().uuidString)"
    }

    @Test func addToRemindersAsksForAccessThenWhichList() async throws {
        let store = FakeRemindersStore()
        store.has("Costco")
        let controller = GroceryExportController(remindersStore: store, defaultsSuite: freshDefaults())

        await controller.addToReminders(list: try list(), checked: [])

        // Access first, then the picker: Groceries first and picked, then the member's own list.
        #expect(store.accessRequests == 1)
        let picker = try #require(controller.listPicker)
        #expect(picker.lists == ["Groceries", "Costco"])
        #expect(picker.selected == "Groceries")
        #expect(picker.preview.map(\.title) == ["1 ½ + 8 oz Yellow Onion", "Salt"])
        #expect(store.lists["Groceries"] == nil)

        var chosen = picker
        chosen.selected = "Costco"
        await controller.finish(chosen)

        #expect(controller.listPicker == nil)
        #expect(controller.message == "Added 2 items to Costco")
        #expect(controller.lastList == "Costco")

        // Next time the list used last is picked to start with, and nothing is added twice.
        await controller.addToReminders(list: try list(), checked: [])
        let again = try #require(controller.listPicker)
        #expect(again.selected == "Costco")
        await controller.finish(again)
        #expect(controller.message == "Costco already has everything")
    }

    @Test func deniedAccessShowsTheSettingsMessageAndNoPicker() async throws {
        let store = FakeRemindersStore(answers: .denied)
        let controller = GroceryExportController(remindersStore: store, defaultsSuite: freshDefaults())

        await controller.addToReminders(list: try list(), checked: [])

        #expect(controller.showsAccessDenied)
        #expect(controller.errorMessage == "Reminders is off for this app. Turn it on in Settings.")
        #expect(controller.listPicker == nil)
        #expect(store.lists.isEmpty)
    }

    @Test func everythingCheckedOffSaysSoWithoutAskingForAccess() async throws {
        let store = FakeRemindersStore()
        let controller = GroceryExportController(remindersStore: store, defaultsSuite: freshDefaults())

        await controller.addToReminders(list: try list(), checked: ["i-onion", "i-salt", "i-pepper"])

        #expect(controller.errorMessage == "Nothing to add: every item is checked off.")
        #expect(store.accessRequests == 0)
        #expect(controller.listPicker == nil)
    }

    @Test func remindersFollowTheStoreAisleOrder() throws {
        let json = #"""
            {"week": "2026-W38", "status": "draft", "pantryApplied": true,
             "categories": [
               {"category": "produce", "items": [
                 {"ingredientKey": "i-zucchini", "name": "Zucchini", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "toBuy", "recipes": []},
                 {"ingredientKey": "i-pepper", "name": "Pepper", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "toBuy", "recipes": []}]},
               {"category": "bakery", "items": [
                 {"ingredientKey": "i-tortillas", "name": "Tortillas", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "toBuy", "recipes": []}]},
               {"category": "pantry", "items": [
                 {"ingredientKey": "i-cavatappi", "name": "Cavatappi", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "toBuy", "recipes": []},
                 {"ingredientKey": "i-oil", "name": "Cooking Oil", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "inPantry", "recipes": []}]}
             ],
             "skipped": [], "skippedItems": []}
            """#
        let list = try JSONCoding.makeDecoder().decode(GroceryList.self, from: Data(json.utf8))

        let drafts = GroceryReminderPlan.drafts(for: list, checked: [])

        #expect(drafts.map(\.title) == ["Zucchini", "Pepper", "Tortillas", "Cavatappi"])
        #expect(drafts.map(\.notes) == ["Produce", "Produce", "Bakery", "Pantry"])
    }

    // MARK: Sending to a list app

    /// A stand-in for a list app that keeps DinnerOS's aisles instead of sorting its own, so
    /// the header branch is covered without inventing a second real vendor.
    private let aisleKeepingApp = GroceryListApp(
        id: "test-aisles", name: "Test List", systemImage: "list.bullet",
        sortsIntoItsOwnAisles: false, guide: [], launchURL: nil, appStoreURL: nil)

    @Test func anyListGetsOneItemPerLineWithAmountsAndNoAisleHeaders() throws {
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        let text = GroceryListAppPlan.text(for: drafts, app: .anyList)

        // Headers are left out: AnyList turns every pasted line into an item, so "Produce"
        // would arrive as something to buy. The aisle order still survives in the line order.
        #expect(
            text == """
                1 ½ + 8 oz Yellow Onion
                Salt
                """)
        #expect(!text.hasSuffix("\n"))
    }

    @Test func anAppThatKeepsOurAislesGetsAHeaderBeforeEachRun() throws {
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: [])

        let lines = GroceryListAppPlan.lines(for: drafts, app: aisleKeepingApp)

        #expect(lines == ["Produce", "1 ½ + 8 oz Yellow Onion", "Spices", "Salt"])
    }

    @Test func aisleHeadersAreNotRepeatedWithinOneAisle() throws {
        let json = #"""
            {"week": "2026-W38", "status": "draft", "pantryApplied": true,
             "categories": [
               {"category": "produce", "items": [
                 {"ingredientKey": "i-zucchini", "name": "Zucchini", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "toBuy", "recipes": []},
                 {"ingredientKey": "i-leek", "name": "Leek", "amounts": [], "quantityText": "",
                  "unquantified": true, "status": "toBuy", "recipes": []}]}
             ],
             "skipped": [], "skippedItems": []}
            """#
        let list = try JSONCoding.makeDecoder().decode(GroceryList.self, from: Data(json.utf8))
        let drafts = GroceryReminderPlan.drafts(for: list, checked: [])

        #expect(GroceryListAppPlan.lines(for: drafts, app: aisleKeepingApp) == ["Produce", "Zucchini", "Leek"])
    }

    @Test func aListAppLeavesOutTheSameLinesTheRemindersExportDoes() throws {
        // Checked off, and already in the pantry: neither is something to buy, so neither is
        // pasted — the same rule `GroceryReminderPlan.drafts` applies.
        let drafts = GroceryReminderPlan.drafts(for: try list(), checked: ["i-salt"])

        let text = GroceryListAppPlan.text(for: drafts, app: .anyList)

        #expect(text == "1 ½ + 8 oz Yellow Onion")
        #expect(!text.contains("Salt"))
        #expect(!text.contains("Black Pepper"))
    }

    @Test func everythingCheckedOffIsNothingToSend() throws {
        let controller = GroceryExportController(
            remindersStore: FakeRemindersStore(), defaultsSuite: freshDefaults())

        controller.send(list: try list(), checked: ["i-onion", "i-salt", "i-pepper"], to: .anyList)

        // The guide still opens, so the tap visibly does something; it has nothing to copy.
        let handoff = try #require(controller.listAppGuide)
        #expect(handoff.drafts.isEmpty)
        #expect(handoff.text.isEmpty)
        #expect(controller.message == nil)
    }

    @Test func sendingShowsTheGuideEveryTimeAndCopiesOnlyFromIt() throws {
        let controller = GroceryExportController(
            remindersStore: FakeRemindersStore(), defaultsSuite: freshDefaults())

        controller.send(list: try list(), checked: [], to: .anyList)

        // Nothing is copied or reported until the member taps the guide's button.
        let handoff = try #require(controller.listAppGuide)
        #expect(handoff.app == .anyList)
        #expect(handoff.text == "1 ½ + 8 oz Yellow Onion\nSalt")
        #expect(controller.message == nil)

        controller.copyForListApp(handoff)
        #expect(controller.message == "List copied")

        // The guide shows again on the next tap: there's no "don't show again".
        controller.listAppGuide = nil
        controller.send(list: try list(), checked: ["i-salt"], to: .anyList)
        #expect(try #require(controller.listAppGuide).text == "1 ½ + 8 oz Yellow Onion")
    }

    @Test func anyListsGuideHasFiveStepsWithPicturesAndALaunchPath() {
        let app = GroceryListApp.anyList
        #expect(app.guide.map(\.imageName) == (1...5).map { "AnyListGuideStep\($0)" })
        #expect(String(localized: app.guide[0].text) == "Open your list in AnyList and tap Add Item.")
        #expect(
            String(localized: app.guide[1].text) == "Tap the paste list icon at the top right, next to the book.")
        #expect(String(localized: app.guide[2].text) == "Tap the empty area, then tap Paste.")
        #expect(String(localized: app.guide[3].text) == "Each line becomes its own item. Tap the check mark.")
        #expect(String(localized: app.guide[4].text) == "Your items are added and sorted into aisles.")
        for step in app.guide {
            #expect(!String(localized: step.imageDescription).isEmpty)
            #expect(!String(localized: step.text).contains("—"))
        }
        #expect(app.launchURL?.scheme == "anylist")
        #expect(app.appStoreURL?.absoluteString == "https://apps.apple.com/app/id522167641")
    }

    @Test func copyingForAListAppDoesntChooseARemindersList() throws {
        let controller = GroceryExportController(
            remindersStore: FakeRemindersStore(), defaultsSuite: freshDefaults())

        controller.send(list: try list(), checked: [], to: .anyList)
        controller.copyForListApp(try #require(controller.listAppGuide))

        // Copying for AnyList writes nothing to Reminders, so it says nothing about its lists.
        #expect(controller.lastList == nil)
    }

    // MARK: Share and copy text

    @Test func shareAndCopyTextIsExactlyTheGroceryListFormatterOutput() throws {
        let week = try week()
        let list = try list()

        // Both actions send `GroceryListModel.plainText()`, which is this call.
        let text = GroceryListText.make(list, week: week, weekStartsOn: .mon, checked: ["i-salt"], locale: locale)

        #expect(
            text == """
                Grocery List: \(week.rangeLabel(weekStartsOn: .mon, locale: locale))

                Produce
                - [ ] Yellow Onion, 1 ½ + 8 oz

                Spices
                - [x] Salt (pantry staple)
                - [ ] Black Pepper, 1 tsp + as needed (in pantry)

                Not included
                - Retired Stew: The recipe is no longer in this household.
                """)
    }

    @Test func anEmptyListHasNothingToCopyOrShare() throws {
        let session = AuthSession(
            api: AuthAPI(client: APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)))),
            store: InMemoryTokenStore(session: StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)))
        let json = #"""
            {"week": "2026-W47", "status": "draft", "pantryApplied": true, "categories": [],
             "skipped": [], "skippedItems": []}
            """#
        let empty = try JSONCoding.makeDecoder().decode(GroceryList.self, from: Data(json.utf8))
        let model = GroceryListModel.preview(session: session, list: empty, checked: [])

        // Copy would otherwise say "Copied" over nothing.
        #expect(model.plainText(locale: locale) == nil)
    }

    @Test func theModelsPlainTextMatchesTheFormatterForTheSameChecks() throws {
        let session = AuthSession(
            api: AuthAPI(client: APIClient(baseURL: try #require(URL(string: Fixtures.baseURLString)))),
            store: InMemoryTokenStore(session: StoredSession(tokens: Fixtures.tokens(), user: Fixtures.user)))
        let model = GroceryListModel.preview(session: session, list: try list(), checked: ["i-salt"])

        let fromModel = try #require(model.plainText(locale: locale))

        #expect(
            fromModel
                == GroceryListText.make(
                    try list(), week: model.week, weekStartsOn: model.weekStartsOn, checked: ["i-salt"], locale: locale)
        )
    }

    /// The share sheet shows the app's icon for "Grocery List: Dec 6-12", not a blank
    /// placeholder (Hark's build 136 review): the image is in the app.
    @Test func theSharePreviewHasTheAppsIcon() {
        #expect(UIImage(named: GroceryShareText.previewImageName) != nil)
    }
}
