import Foundation
import SwiftUI
import Testing

@testable import DinnerOS

/// Ingredient photos (Hark's build 124 review): Ground Turkey filled its tile edge to edge,
/// Black Pepper showed a square card inside the circle, and a Shared Recipes recipe's rows had
/// no photos.
struct IngredientPhotoFitTests {
    private let base = "https://img.hellofresh.com/f_auto,fl_lossy,q_auto,w_1200/hellofresh_s3/ingredient/"

    @Test func thePhotoURLSaysHowToFrameIt() {
        #expect(IngredientPhotoFit(url: URL(string: base + "5613edec-98a80922.png#fit=plate")) == .plate)
        #expect(IngredientPhotoFit(url: URL(string: base + "5566dc00-b5daf661.png#fit=zoom")) == .zoom)
        #expect(IngredientPhotoFit(url: URL(string: base + "554a3575-701b4bc8.png")) == .asIs)
        #expect(IngredientPhotoFit(url: nil) == .asIs)
    }

    @Test func aPlatedPhotoSitsSmallerOnADrawnPlateAndAZoomedOneCloser() {
        #expect(IngredientPhotoFit.asIs.photoScale == 1)
        #expect(IngredientPhotoFit.asIs.plateScale == nil)
        #expect(IngredientPhotoFit.asIs.contentMode == .fill)
        let plate = IngredientPhotoFit.plate
        #expect(plate.photoScale < 1)
        #expect(plate.contentMode == .fit)
        // The photo fits inside the plate it sits on.
        #expect(plate.photoScale < (plate.plateScale ?? 0))
        #expect(IngredientPhotoFit.zoom.photoScale > 1.5)
        #expect(IngredientPhotoFit.zoom.plateScale == nil)
    }

    /// The framing rides in the fragment: the photo server is asked for the same file, sized
    /// for the tile, with the fragment kept for the frame.
    @Test func theFragmentSurvivesSizing() throws {
        let url = try #require(URL(string: base + "5613edec-98a80922.png#fit=plate"))
        let sized = RecipeImageURL.sized(url, pixelWidth: 144)
        #expect(sized.absoluteString.contains("w_"))
        #expect(IngredientPhotoFit(url: sized) == .plate)
    }

    @Test func aSharedRecipesRowReadsItsPhoto() throws {
        let decoder = JSONCoding.makeDecoder()
        var json = try #require(JSONSerialization.jsonObject(with: CatalogFixtures.detail) as? [String: Any])
        var lines = try #require(json["ingredients"] as? [[String: Any]])
        let photo = base + "5566dc00-b5daf661.png#fit=zoom"
        lines[0]["imageUrl"] = photo
        json["ingredients"] = lines
        let recipe = try decoder.decode(CatalogRecipe.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(recipe.ingredients.first?.imageURL?.absoluteString == photo)
        // An older server sends none.
        let plain = try decoder.decode(CatalogRecipe.self, from: CatalogFixtures.detail)
        #expect(plain.ingredients.first?.imageURL == nil)
    }
}
