import SwiftUI
import Testing
import UIKit

@testable import DinnerOS

/// A held meal card lifts a short preview above its menu, not the whole card, so a small iPhone
/// has room for every row of Move To (Hark's build 123 review, round 9: Unscheduled was out of
/// reach under the lifted card).
@MainActor
struct MealCardMenuPreviewTests {
    @Test func thePreviewIsShortEvenWithALongName() {
        for name in ["Tomato Soup", "One-Pan Beef Stir-Fry Tacos with Pickled Onions and Lime Crema"] {
            let summary = RecipeSummary.placeholder(id: "r1", name: name, imageURLString: nil)
            let host = UIHostingController(rootView: MealCardMenuPreview(summary: summary, day: "Sunday"))
            let size = host.sizeThatFits(in: CGSize(width: 400, height: 1000))
            // A whole meal card is over 400 points tall; the preview leaves the menu the rest.
            #expect(size.height <= 120, "\(name): \(size.height)")
            #expect(size.width <= 300)
        }
    }
}
