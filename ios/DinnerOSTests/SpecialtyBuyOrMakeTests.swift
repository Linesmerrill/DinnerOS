import Testing

@testable import DinnerOS

/// Buy or make one sauce from the meal's ingredients (Merrill, Dec 6).
struct SpecialtyBuyOrMakeTests {
    private let items = SpecialtyPreviewData.items

    @Test func aRecipeLineFindsItsSauceByAnyCaseOrPunctuation() {
        #expect(SpecialtyBuyOrMake.specialty(named: "tex mex paste", in: items)?.id == "tex-mex-paste")
        #expect(SpecialtyBuyOrMake.specialty(named: "Sweet Soy Glaze", in: items)?.id == "sweet-soy-glaze")
        #expect(SpecialtyBuyOrMake.specialty(named: "Soy Sauce", in: items) == nil)
        #expect(SpecialtyBuyOrMake.specialty(named: "", in: items) == nil)
    }

    @Test func boughtUnlessTheHouseholdMakesIt() {
        // No choice yet: the server buys it.
        #expect(!SpecialtyBuyOrMake.isMade(SpecialtyPreviewData.glaze))
        // A batch in force: made.
        #expect(SpecialtyBuyOrMake.isMade(SpecialtyPreviewData.southwest))
    }

    @Test func makeItYourselfPrefersTheHouseBatch() {
        #expect(SpecialtyBuyOrMake.makeOptionID(SpecialtyPreviewData.southwest) == "southwest-spice-blend.batch")
        // No batch: the default mix of store ingredients.
        #expect(SpecialtyBuyOrMake.makeOptionID(SpecialtyPreviewData.glaze) == "sweet-soy-glaze.store")
    }
}
