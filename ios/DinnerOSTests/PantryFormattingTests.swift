import Foundation
import Testing

@testable import DinnerOS

struct PantryFormattingTests {
    private let denver = TimeZone(identifier: "America/Denver") ?? .gmt

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) throws -> Date {
        try #require(
            PantryDate.calendar(timeZone: denver).date(
                from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    // MARK: - Grouping and ordering

    @Test func sectionsFollowAisleOrderThenName() {
        let items = [
            PantryFixtures.item(id: "1", name: "sugar", category: "pantry"),
            PantryFixtures.item(id: "2", name: "Mystery", category: "future-aisle"),
            PantryFixtures.item(id: "3", name: "Basil", category: "produce"),
            PantryFixtures.item(id: "4", name: "Almond Flour", category: "pantry"),
            PantryFixtures.item(id: "5", name: "Apples", category: "produce"),
            PantryFixtures.item(id: "6", name: "Ice", category: "other"),
            PantryFixtures.item(id: "7", name: "Butter", category: "dairy-eggs"),
        ]

        let sections = PantryList.sections(items)

        #expect(sections.map(\.category) == ["produce", "dairy-eggs", "pantry", "other", "future-aisle"])
        #expect(sections.map(\.title) == ["Produce", "Dairy & Eggs", "Pantry", "Other", "Future-Aisle"])
        #expect(sections[0].items.map(\.displayName) == ["Apples", "Basil"])
        #expect(sections[2].items.map(\.displayName) == ["Almond Flour", "sugar"])
    }

    @Test func sameNamesSortByID() {
        let items = [
            PantryFixtures.item(id: "b", name: "Salt", category: "spices"),
            PantryFixtures.item(id: "a", name: "salt", category: "spices"),
        ]
        #expect(PantryList.sorted(items).map(\.id) == ["a", "b"])
    }

    @Test func statusFilterAndSearchNarrowTheSections() {
        let items = [
            PantryFixtures.item(id: "1", name: "Jalapeño", category: "produce", status: .low),
            PantryFixtures.item(id: "2", name: "Carrots", category: "produce", status: .out),
            PantryFixtures.item(id: "3", name: "Salt", category: "spices", status: .low),
        ]

        #expect(PantryList.sections(items, status: .low).flatMap { $0.items.map(\.id) } == ["1", "3"])
        #expect(PantryList.sections(items, status: .out).map(\.category) == ["produce"])
        #expect(PantryList.sections(items, search: " jalapeno ").flatMap { $0.items.map(\.id) } == ["1"])
        #expect(PantryList.sections(items, search: "SAL", status: .low).flatMap { $0.items.map(\.id) } == ["3"])
        #expect(PantryList.sections(items, search: "salt", status: .out).isEmpty)
        #expect(PantryList.sections(items, search: "   ").count == 2)
    }

    // MARK: - Expired items

    /// Past its date, an item's pill says Expired and the Out filter shows it, whatever its status
    /// says (Merrill, 1.0: Sour Cream "Expired" with an In Stock pill). Today, or a later date,
    /// or no date, keeps its own status; an item marked out stays out.
    @Test func anItemPastItsDateShowsAsExpiredAndOut() throws {
        let today = try date(2026, 11, 30, hour: 9)
        var yogurt = PantryFixtures.item(id: "2", name: "Greek Yogurt", expiresOn: "2026-11-29")
        yogurt.storedOn = "2026-10-01"
        let items = [
            PantryFixtures.item(id: "1", name: "Sour Cream", expiresOn: "2026-11-27"),
            yogurt,
            PantryFixtures.item(id: "3", name: "Milk", expiresOn: "2026-11-30"),
            PantryFixtures.item(id: "4", name: "Cheddar"),
            PantryFixtures.item(id: "5", name: "Cream", status: .low, expiresOn: "2026-11-01"),
            PantryFixtures.item(id: "6", name: "Butter", status: .out, expiresOn: "2026-11-01"),
            PantryFixtures.item(id: "7", name: "Eggs", status: .low, expiresOn: "2026-12-10"),
        ]
        let shown = Dictionary(
            uniqueKeysWithValues: items.map { ($0.displayName, $0.shownStatus(today: today, timeZone: denver)) })
        #expect(shown["Sour Cream"] == .expired)
        #expect(shown["Greek Yogurt"] == .expired)
        #expect(shown["Milk"] == .status(.inStock))
        #expect(shown["Cheddar"] == .status(.inStock))
        #expect(shown["Cream"] == .expired)
        #expect(shown["Butter"] == .status(.out))
        #expect(shown["Eggs"] == .status(.low))
        #expect(PantryShownStatus.expired.title == "Expired")
        #expect(PantryShownStatus.status(.inStock).title == "In Stock")
        #expect(items[0].isExpired(today: today, timeZone: denver))
        #expect(!items[5].isExpired(today: today, timeZone: denver))

        let ids = { (filter: PantryStatusFilter) in
            PantryList.sections(items, status: filter, today: today, timeZone: denver).flatMap { $0.items.map(\.id) }
        }
        #expect(Set(ids(.out)) == ["1", "2", "5", "6"])
        #expect(ids(.low) == ["7"])
        #expect(ids(.all).count == items.count)
        #expect(
            PantryList.sections(items, search: "Sour cream", status: .out, today: today, timeZone: denver)
                .flatMap { $0.items.map(\.id) } == ["1"])
    }

    // MARK: - Expiry

    @Test(arguments: [
        ("2026-09-14", -1, "Past its date, Sep 14, 2026"),
        ("2026-09-15", 0, "Expires today"),
        ("2026-09-16", 1, "Expires tomorrow"),
        ("2026-09-18", 3, "Expires in 3 days"),
        ("2026-10-15", 30, "Expires in 30 days"),
    ])
    func expiryText(expiresOn: String, days: Int, text: String) throws {
        let expiry = try #require(
            PantryExpiry(expiresOn: expiresOn, today: try date(2026, 9, 15, hour: 23), timeZone: denver))
        #expect(expiry.daysRemaining == days)
        #expect(expiry.text(locale: Locale(identifier: "en_US")) == text)
        #expect(expiry.isExpired == (days < 0))
        #expect(expiry.isSoon == (0...3).contains(days))
    }

    /// Past its date, a fridge item and a frozen or dated-when-stored one read the same, with the
    /// date (Hark's build 123 review, round 12: "Past its best-by date" on Greek Yogurt and
    /// "Expired" on Sour Cream, beside the same Expired pill).
    @Test func bothKindsOfDateReadTheSameOncePast() throws {
        let today = try date(2026, 11, 30, hour: 9)
        let past = try #require(PantryExpiry(expiresOn: "2026-11-27", today: today, timeZone: denver))
        let en = Locale(identifier: "en_US")
        #expect(past.text(locale: en) == "Past its date, Nov 27, 2026")
        #expect(past.text(locale: en, frozen: true) == "Past its date, Nov 27, 2026")
        let ahead = try #require(PantryExpiry(expiresOn: "2026-12-21", today: today, timeZone: denver))
        #expect(ahead.text(locale: en, frozen: true) == "Best by Dec 21, 2026")
    }

    /// An expired row shows no "~100% left" ring beside its Expired pill; one still good does
    /// (Hark's build 123 review, round 12).
    @Test func anExpiredItemShowsNoEstimate() throws {
        let today = try date(2026, 11, 30, hour: 9)
        let estimate = PantryFixtures.estimate()
        let sour = PantryFixtures.item(id: "1", name: "Sour Cream", expiresOn: "2026-11-27", estimate: estimate)
        let butter = PantryFixtures.item(id: "2", name: "Butter", expiresOn: "2026-12-21", estimate: estimate)
        let undated = PantryFixtures.item(id: "3", name: "Olive Oil", estimate: estimate)
        #expect(sour.shownEstimate(today: today, timeZone: denver) == nil)
        #expect(butter.shownEstimate(today: today, timeZone: denver) != nil)
        #expect(undated.shownEstimate(today: today, timeZone: denver) != nil)
    }

    @Test func farExpiryShowsTheDate() throws {
        let expiry = try #require(PantryExpiry(expiresOn: "2027-03-01", today: try date(2026, 9, 15), timeZone: denver))
        #expect(expiry.text(locale: Locale(identifier: "en_US")) == "Expires Mar 1, 2027")
        #expect(!expiry.isSoon)
    }

    @Test func expiryCountsCalendarDaysAcrossDaylightSavingTime() throws {
        let today = try date(2026, 10, 31)
        let expiry = try #require(PantryExpiry(expiresOn: "2026-11-02", today: today, timeZone: denver))
        #expect(expiry.daysRemaining == 2)
    }

    @Test(arguments: [nil, "", "2026-02-30", "2026-9-15", "15/09/2026", "2026-13-01", "+026-09-15"])
    func invalidExpiryDatesAreIgnored(expiresOn: String?) throws {
        #expect(PantryExpiry(expiresOn: expiresOn, today: try date(2026, 9, 15), timeZone: denver) == nil)
    }

    @Test func datesRoundTripInTheGivenTimeZone() throws {
        let parsed = try #require(PantryDate.date(from: "2026-12-31", timeZone: denver))
        #expect(PantryDate.string(from: parsed, timeZone: denver) == "2026-12-31")
        #expect(PantryDate.string(from: try date(2026, 1, 2, hour: 23), timeZone: denver) == "2026-01-02")
    }

    // MARK: - Amounts

    @Test func amountText() {
        let english = Locale(identifier: "en_US")
        let cups = PantryFixtures.item(quantity: "3/2", quantityValue: 1.5, unit: "cup")
        let count = PantryFixtures.item(quantity: "2", quantityValue: 2, unit: "count")
        let clove = PantryFixtures.item(quantity: "1", quantityValue: 1, unit: "clove")
        let unknown = PantryFixtures.item(quantity: "2", quantityValue: 2, unit: "sprig")
        let none = PantryFixtures.item()

        #expect(PantryFormat.amount(cups, locale: english) == "1 ½ cups")
        #expect(PantryFormat.amount(count, locale: english) == "2")
        #expect(PantryFormat.amount(clove, locale: english) == "1 clove")
        #expect(PantryFormat.amount(unknown, locale: english) == "2 sprig")
        #expect(PantryFormat.amount(none, locale: english) == nil)
    }

    /// Only exactly one is singular. The old `> 1` rule read zero as singular, so an item
    /// used up rendered "0 cup".
    @Test func emptyAndFractionalAmountsAgreeWithTheirUnit() {
        let english = Locale(identifier: "en_US")
        let empty = PantryFixtures.item(quantity: "0", quantityValue: 0, unit: "cup")
        let half = PantryFixtures.item(quantity: "1/2", quantityValue: 0.5, unit: "cup")
        let one = PantryFixtures.item(quantity: "1", quantityValue: 1, unit: "cup")
        let many = PantryFixtures.item(quantity: "2", quantityValue: 2, unit: "cup")
        let emptyCount = PantryFixtures.item(quantity: "0", quantityValue: 0, unit: "count")

        #expect(PantryFormat.amount(empty, locale: english) == "0 cups")
        #expect(PantryFormat.amount(half, locale: english) == "½ cup")
        #expect(PantryFormat.amount(one, locale: english) == "1 cup")
        #expect(PantryFormat.amount(many, locale: english) == "2 cups")
        // A count still has no label to agree with.
        #expect(PantryFormat.amount(emptyCount, locale: english) == "0")
    }

    @Test func onlyExactlyOneIsSingular() {
        #expect(RecipeFormat.isPlural(0))
        #expect(!RecipeFormat.isPlural(0.5))
        #expect(!RecipeFormat.isPlural(1))
        #expect(RecipeFormat.isPlural(1.5))
        #expect(RecipeFormat.isPlural(2))
        // No number to agree with keeps the singular label.
        #expect(!RecipeFormat.isPlural(nil))
    }

    @Test func unitPickerKeepsUnknownCodes() {
        #expect(PantryUnit.options(including: "cup") == PantryUnit.codes)
        #expect(PantryUnit.options(including: "sprig").last == "sprig")
        #expect(PantryUnit.pickerLabel("count") == "Count")
        #expect(PantryUnit.pickerLabel("floz") == "fl oz")
    }

    // MARK: - Bulk summary

    @Test func bulkSummaryNamesMissingItems() {
        let one = PantryBulkOutcome(status: .low, updatedCount: 1, missingCount: 0, missingNames: [])
        let named = PantryBulkOutcome(status: .out, updatedCount: 3, missingCount: 2, missingNames: ["Salt", "Flour"])
        let unnamed = PantryBulkOutcome(status: .inStock, updatedCount: 0, missingCount: 2, missingNames: ["Salt"])

        #expect(one.summary == "Marked 1 item as low.")
        #expect(
            named.summary
                == "Marked 3 items as out. Salt and Flour were no longer in the pantry. Someone may have removed them.")
        #expect(
            unnamed.summary
                == "Marked 0 items as in stock. 2 items were no longer in the pantry. Someone may have removed them.")
    }
}
