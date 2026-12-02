import Foundation
import Testing

@testable import DinnerOS

struct PantryUsageFormattingTests {
    private let locale = Locale(identifier: "en_US")

    @Test func remainingTextForRowsVoiceOverAndDetail() {
        let estimate = PantryFixtures.estimate()

        #expect(PantryUsageFormat.remainingShort(estimate, locale: locale) == "~31% left (5 Tbsp)")
        #expect(PantryUsageFormat.remainingSpoken(estimate, locale: locale) == "About 31% left, about 5 Tbsp")
        #expect(PantryUsageFormat.remainingAmount(estimate, locale: locale) == "5 Tbsp of 16 Tbsp")
    }

    /// A package of cream cheese is tracked in ounces, so the row says how much is in it
    /// rather than "1 package, ~100% left". An estimate is rounded to the half unit it can
    /// honestly claim.
    @Test func theRowSaysHowMuchIsLeft() {
        let full = PantryFixtures.estimate(percentRemaining: 100, unit: "oz", start: 8, remaining: 8)
        #expect(PantryUsageFormat.remainingShort(full, locale: locale) == "~100% left (8 oz)")

        let used = PantryFixtures.estimate(percentRemaining: 67, unit: "oz", start: 8, remaining: 5.33)
        #expect(PantryUsageFormat.remainingShort(used, locale: locale) == "~67% left (5.5 oz)")

        let empty = PantryFixtures.estimate(percentRemaining: 0, unit: "oz", start: 8, remaining: 0)
        #expect(PantryUsageFormat.remainingShort(empty, locale: locale) == "~0% left")
    }

    /// ¾ lb of pork is 12 oz, and "1 lb" claimed a third more than was there. Small amounts
    /// round to the quarter; larger ones still round to the half.
    @Test func aSmallAmountKeepsItsQuarter() {
        let pork = PantryFixtures.estimate(percentRemaining: 75, unit: "lb", start: 1, remaining: 0.75)
        #expect(PantryUsageFormat.remainingShort(pork, locale: locale) == "~75% left (0.75 lb)")

        let rice = PantryFixtures.estimate(percentRemaining: 50, unit: "lb", start: 5, remaining: 2.49)
        #expect(PantryUsageFormat.remainingShort(rice, locale: locale) == "~50% left (2.5 lb)")

        let garlic = PantryFixtures.estimate(percentRemaining: 88, unit: "clove", start: 8, remaining: 7)
        #expect(PantryUsageFormat.remainingShort(garlic, locale: locale) == "~88% left (7 cloves)")
    }

    /// The amount never contradicts the percentage beside it: 85% of 1 lb of butter rounded
    /// to the quarter read "~85% left (0.75 lb)", which is 75% (Hark's review, build 123).
    /// When the coarse step is too far off, a finer one is used.
    @Test func theAmountAgreesWithThePercentage() {
        let butter = PantryFixtures.estimate(percentRemaining: 85, unit: "lb", start: 1, remaining: 0.85)
        #expect(PantryUsageFormat.remainingShort(butter, locale: locale) == "~85% left (0.85 lb)")

        let rice = PantryFixtures.estimate(percentRemaining: 55, unit: "lb", start: 5, remaining: 2.74)
        #expect(PantryUsageFormat.remainingShort(rice, locale: locale) == "~55% left (2.7 lb)")

        // Every percentage of a pound agrees with its amount within the allowed points.
        for percent in 1...100 {
            let value = Double(percent) / 100
            let shown = PantryUsageFormat.glanceValue(value, start: 1, percent: percent)
            #expect(
                abs(shown * 100 - Double(percent)) <= PantryUsageFormat.glanceAgreement,
                "\(percent)% shows \(shown) lb")
        }
    }

    /// Garlic read "8 cloves" under its name and "~88% left (7 cloves)" under that (Hark's
    /// build 121 review, item 15). The row shows one amount, what's left, and the percentage
    /// beside it doesn't repeat it. A count is whole.
    @Test func theRowShowsOneAmount() {
        func row(_ item: PantryItem) -> [String] {
            let amount = PantryUsageFormat.rowAmount(item, locale: locale)
            let estimate = item.estimate.map { PantryUsageFormat.remainingShort($0, besides: amount, locale: locale) }
            return [amount ?? "", estimate ?? ""]
        }
        let garlic = PantryFixtures.item(
            name: "Garlic", quantity: "8", quantityValue: 8, unit: "clove",
            estimate: PantryFixtures.estimate(percentRemaining: 88, unit: "clove", start: 8, remaining: 7.04))
        #expect(row(garlic) == ["7 cloves", "~88% left"])

        let partClove = PantryFixtures.item(
            name: "Garlic", quantity: "8", quantityValue: 8, unit: "clove",
            estimate: PantryFixtures.estimate(percentRemaining: 81, unit: "clove", start: 8, remaining: 6.5))
        #expect(row(partClove) == ["7 cloves", "~81% left"])

        let lastClove = PantryFixtures.item(
            name: "Garlic", quantity: "8", quantityValue: 8, unit: "clove",
            estimate: PantryFixtures.estimate(percentRemaining: 4, unit: "clove", start: 8, remaining: 0.3))
        #expect(row(lastClove) == ["1 clove", "~4% left"])

        let onions = PantryFixtures.item(
            name: "Yellow Onions", quantity: "3", quantityValue: 3, unit: "count",
            estimate: PantryFixtures.estimate(percentRemaining: 67, unit: "count", start: 3, remaining: 2))
        #expect(row(onions) == ["2", "~67% left"])

        let butter = PantryFixtures.item(
            quantity: "1", quantityValue: 1, unit: "lb",
            estimate: PantryFixtures.estimate(percentRemaining: 85, unit: "lb", start: 1, remaining: 0.85))
        #expect(row(butter) == ["0.85 lb", "~85% left"])

        // Tracked in another unit than the item's: both stay, each saying something different.
        let creamCheese = PantryFixtures.item(
            name: "Cream Cheese", quantity: "1", quantityValue: 1, unit: "package",
            estimate: PantryFixtures.estimate(percentRemaining: 100, unit: "oz", start: 8, remaining: 8))
        #expect(row(creamCheese) == ["1 package", "~100% left (8 oz)"])

        // Nothing left by the estimate: the amount the item was given.
        let empty = PantryFixtures.item(
            name: "Garlic", quantity: "8", quantityValue: 8, unit: "clove",
            estimate: PantryFixtures.estimate(percentRemaining: 0, unit: "clove", start: 8, remaining: 0))
        #expect(row(empty) == ["8 cloves", "~0% left"])

        #expect(PantryUsageFormat.rowAmount(PantryFixtures.item(quantity: "2", quantityValue: 2, unit: "lb")) == "2 lb")
    }

    /// Every row has a line under its name: the amount when there is one, plain words when
    /// there's none (Hark's build 124 review: an expired Whole Milk with no amount said only
    /// Expired).
    @Test func everyRowHasAnAmountLine() {
        let milk = PantryFixtures.item(
            name: "Whole Milk", quantity: "64", quantityValue: 64, unit: "floz", expiresOn: "2026-11-28")
        #expect(PantryUsageFormat.rowAmountLine(milk, locale: locale) == "64 fl oz")
        let noAmount = PantryFixtures.item(name: "Whole Milk", status: .low, expiresOn: "2026-11-28")
        #expect(PantryUsageFormat.rowAmount(noAmount, locale: locale) == nil)
        #expect(PantryUsageFormat.rowAmountLine(noAmount, locale: locale) == "No amount set")
        let out = PantryFixtures.item(name: "Whole Milk", status: .out)
        #expect(PantryUsageFormat.rowAmountLine(out, locale: locale) == "None left")
    }

    @Test func levelFollowsTheThreshold() {
        #expect(PantryUsageFormat.level(PantryFixtures.estimate()) == .plenty)
        #expect(PantryUsageFormat.level(PantryFixtures.estimate(percentRemaining: 15, belowThreshold: true)) == .low)
        #expect(PantryUsageFormat.level(PantryFixtures.estimate(percentRemaining: 0, belowThreshold: true)) == .empty)
    }

    @Test func recipeUseCountsRecipes() {
        #expect(
            PantryUsageFormat.recipeUse(PantryFixtures.estimate(recipeCount: 0), locale: locale)
                == "No cooked recipes yet")
        #expect(
            PantryUsageFormat.recipeUse(PantryFixtures.estimate(recipeCount: 1), locale: locale)
                == "1 recipe used 3 Tbsp")
        #expect(
            PantryUsageFormat.recipeUse(PantryFixtures.estimate(recipeCount: 2), locale: locale)
                == "2 recipes used 6 Tbsp")
    }

    @Test func dailyRateNeedsHistory() {
        let learned = PantryFixtures.estimate()
        let unlearned = PantryFixtures.estimate(dailyRate: nil)

        #expect(PantryUsageFormat.dailyRate(learned, locale: locale) == "About 1 Tbsp a day")
        #expect(PantryUsageFormat.dailyRate(unlearned, locale: locale) == "Not enough history yet")
    }

    /// The Other Use row counts what non-recipe use has actually been applied this cycle.
    /// It used to show `dailyRate` — the rate, not the amount — so an item 5 Tbsp down read
    /// "About 1 Tbsp a day" and the decoded `otherUse` was never shown anywhere.
    @Test func otherUseIsTheAmountAppliedNotTheRate() {
        let estimate = PantryFixtures.estimate()

        #expect(PantryUsageFormat.otherUse(estimate, locale: locale) == "5 Tbsp")
        #expect(
            PantryUsageFormat.otherUse(estimate, locale: locale)
                != PantryUsageFormat.dailyRate(estimate, locale: locale))
    }

    /// A pantry row has to say that a percentage is missing a cooked recipe; without it an
    /// item that couldn't be counted looks exactly like one that was deducted.
    @Test func aRowSaysWhenSomeUseCouldntBeCounted() {
        #expect(PantryUsageFormat.skippedRecipesShort(PantryFixtures.estimate()) == nil)
        #expect(
            PantryUsageFormat.skippedRecipesShort(PantryFixtures.estimate(skippedRecipes: 1)) == "some use not counted")
        #expect(
            PantryUsageFormat.skippedRecipesShort(PantryFixtures.estimate(skippedRecipes: 4)) == "some use not counted")
    }

    @Test func skippedRecipesAndThresholds() {
        #expect(PantryUsageFormat.skippedRecipes(PantryFixtures.estimate()) == nil)
        #expect(
            PantryUsageFormat.skippedRecipes(PantryFixtures.estimate(skippedRecipes: 1))
                == "1 recipe couldn’t be counted")
        #expect(
            PantryUsageFormat.skippedRecipes(PantryFixtures.estimate(skippedRecipes: 3))
                == "3 recipes couldn’t be counted")
        #expect(PantryUsageFormat.threshold(80, locale: locale) == "80% used")
        #expect(PantryUsageFormat.thresholdSource(.household) == "Household setting")
        #expect(PantryUsageFormat.thresholdSource(.item) == "Set for this item")
    }

    @Test func estimatedStatusReadsDifferentlyFromAPersonsStatus() {
        let estimated = PantryFixtures.item(status: .low, statusSource: .estimate)
        let person = PantryFixtures.item(status: .low)
        let restocked = PantryFixtures.item(status: .inStock, statusSource: .estimate)

        #expect(PantryUsageFormat.statusTitle(estimated) == "Estimated Low")
        #expect(PantryUsageFormat.statusTitle(person) == "Low")
        #expect(PantryUsageFormat.statusTitle(restocked) == "In Stock")
    }

    @Test func purchaseAmounts() throws {
        let purchases = try JSONCoding.makeDecoder().decode(
            PantryPurchaseListResponse.self, from: PantryFixtures.purchaseHistoryJSON
        ).items

        #expect(PantryUsageFormat.purchaseAmount(purchases[0], locale: locale) == "2 packages, 8 oz each")
        #expect(PantryUsageFormat.purchaseAmount(purchases[1], locale: locale) == "No amount recorded")
        #expect(PantryUsageFormat.purchaseSource(purchases[0].source) == "Restocked")
        #expect(PantryUsageFormat.purchaseSource(purchases[1].source) == "Grocery list")
        #expect(PantryUsageFormat.amount("3/2", value: 1.5, unit: "cup", locale: locale) == "1 ½ cups")
        #expect(PantryUsageFormat.amount("3", value: 3, unit: "count", locale: locale) == "3")
        // Only exactly one is singular. A `> 1` rule wrote "0 cup".
        #expect(PantryUsageFormat.amount("0", value: 0, unit: "cup", locale: locale) == "0 cups")
        #expect(PantryUsageFormat.amount("1/2", value: 0.5, unit: "cup", locale: locale) == "½ cup")
        #expect(PantryUsageFormat.amount("1", value: 1, unit: "cup", locale: locale) == "1 cup")
        #expect(
            PantryUsageFormat.unitSize(
                PantryUnitSize(per: "package", quantity: "8", quantityValue: 8, unit: "oz"), locale: locale)
                == "1 package = 8 oz")
    }
}

struct PantryPurchaseDraftTests {
    private func groceryItems() throws -> [GroceryItem] {
        try JSONCoding.makeDecoder().decode(GroceryList.self, from: PlanFixtures.groceryList).allItems
    }

    private let week = ISOWeek("2026-W38")

    @Test func groceryLineIsPrefilledWithItsFirstAmount() throws {
        let onion = try #require(try groceryItems().first)

        var draft = PantryPurchaseDraft(groceryItem: onion, clientPurchaseID: "client-1")

        #expect(draft.quantityText == "1 1/2")
        #expect(draft.unit == "count")
        #expect(draft.isValid)
        let purchase = try draft.groceryPurchase(for: onion, week: try #require(week))
        #expect(
            purchase
                == NewPantryPurchase(
                    ingredientID: "i-onion", source: .groceryList, quantity: "3/2", unit: "count", week: "2026-W38",
                    clientPurchaseID: "client-1"))

        draft.use(onion.amounts[1])
        #expect(draft.quantityText == "8")
        #expect(draft.unit == "oz")
    }

    @Test func uncataloguedLineWithoutAnAmountIsSentByName() throws {
        let line = try JSONCoding.makeDecoder().decode(
            GroceryItem.self,
            from: Data(
                #"""
                {"ingredientKey":"name:dragon fruit","name":" Dragon Fruit ","amounts":[],"quantityText":"",
                 "unquantified":true,"status":"toBuy","recipes":[]}
                """#.utf8))

        let draft = PantryPurchaseDraft(groceryItem: line)
        let purchase = try draft.groceryPurchase(for: line, week: try #require(week))

        #expect(purchase.name == "Dragon Fruit")
        #expect(purchase.ingredientID == nil)
        #expect(purchase.quantity == nil)
        #expect(purchase.unit == nil)
        #expect(purchase.clientPurchaseID == draft.clientPurchaseID)
        #expect(!draft.clientPurchaseID.isEmpty)
    }

    @Test func invalidAmountsAreRejected() throws {
        let onion = try #require(try groceryItems().first)
        var draft = PantryPurchaseDraft(groceryItem: onion)

        draft.quantityText = "-2"

        #expect(!draft.isValid)
        #expect(draft.quantityError != nil)
        #expect(throws: PantryQuantityError.negative) {
            try draft.groceryPurchase(for: onion, week: try #require(week))
        }
    }

    @Test func packageSizeOnlyForDiscreteUnitsWithAnAmount() throws {
        var draft = PantryPurchaseDraft(clientPurchaseID: "client-2")
        draft.quantityText = "2"
        draft.unit = "package"
        draft.hasUnitSize = true
        draft.unitSizeText = "8"
        draft.unitSizeUnit = "oz"

        #expect(
            try draft.manualPurchase(itemID: "item-butter")
                == NewPantryPurchase(
                    itemID: "item-butter", source: .manual, quantity: "2", unit: "package",
                    unitSize: PantryUnitSizeInput(quantity: "8", unit: "oz"), clientPurchaseID: "client-2"))

        draft.unit = "cup"
        #expect(try draft.manualPurchase(itemID: "item-butter").unitSize == nil)

        draft.unit = "can"
        draft.quantityText = ""
        #expect(draft.unitSizeError != nil)
        #expect(!draft.isValid)

        draft.quantityText = "1"
        draft.unitSizeText = "0"
        #expect(draft.unitSizeError != nil)
    }

    @Test func restockStartsInTheItemsUnitAndSize() {
        let packaged = PantryFixtures.item(
            quantity: "2", quantityValue: 2, unit: "oz",
            unitSize: PantryUnitSize(per: "package", quantity: "1/2", quantityValue: 0.5, unit: "cup"))
        let loose = PantryFixtures.item(quantity: "1", quantityValue: 1, unit: "lb")

        let packagedDraft = PantryPurchaseDraft(item: packaged)
        let looseDraft = PantryPurchaseDraft(item: loose)

        #expect(packagedDraft.unit == "package")
        #expect(packagedDraft.hasUnitSize)
        #expect(packagedDraft.unitSizeText == "1/2")
        #expect(packagedDraft.unitSizeUnit == "cup")
        #expect(looseDraft.unit == "lb")
        #expect(!looseDraft.hasUnitSize)
        #expect(looseDraft.quantityText.isEmpty)
    }

    @Test func itemThresholdEditsSendOnlyRealChanges() throws {
        let inherits = PantryFixtures.item(estimate: PantryFixtures.estimate(lowThresholdPercent: 75))
        var draft = PantryItemDraft(item: inherits)
        #expect(draft.usesHouseholdThreshold)
        #expect(draft.lowThresholdPercent == 75)
        #expect(try draft.changes(from: inherits).lowThresholdPercent == nil)

        draft.usesHouseholdThreshold = false
        draft.lowThresholdPercent = 65
        #expect(try draft.changes(from: inherits).lowThresholdPercent == .percent(65))

        let own = PantryFixtures.item(lowThresholdPercent: 65)
        var ownDraft = PantryItemDraft(item: own)
        #expect(!ownDraft.usesHouseholdThreshold)
        #expect(try ownDraft.changes(from: own).isEmpty)

        ownDraft.usesHouseholdThreshold = true
        #expect(try ownDraft.changes(from: own) == PantryItemChanges(lowThresholdPercent: .household))
    }
}
