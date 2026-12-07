import SwiftUI
import Testing
import UIKit

@testable import DinnerOS

/// Build 131's full run: on Your Meals, "Beef Flautas Supreme" fit on one line beside the
/// two-line "Spicy-Sweet Szechuan Portobello Lo Mein", so the cards were 22 points apart and
/// their stars weren't level. Every name in the row now keeps the tallest name's height.
@MainActor
struct CardTitleRowTests {
    @Test func theRowKeepsTheTallestName() {
        var value: CGFloat = 0
        for height in [22.0, 44.0, 21.5] as [CGFloat] {
            CardTitleHeightKey.reduce(value: &value) { height }
        }
        #expect(value == 44)
    }

    /// A one-line name given the row's height takes it, so the rows under it start level with
    /// the two-line neighbour's.
    @Test func aShortNameTakesTheRowsHeight() {
        func height(rowHeight: CGFloat?) -> CGFloat {
            let title = CardTitle(name: "Beef Flautas Supreme", reservesHeight: false)
                .environment(\.cardTitleRowHeight, rowHeight)
                .frame(width: 300)
            return UIHostingController(rootView: title).sizeThatFits(in: CGSize(width: 300, height: 1000)).height
        }
        let alone = height(rowHeight: nil)
        #expect(alone < 30)
        #expect(height(rowHeight: 44) >= 44)
    }

    /// Without a row around it, a card keeps the name's own height (build 121: no empty line
    /// above the row under it).
    @Test func outsideARowTheNameKeepsItsOwnHeight() {
        let title = CardTitle(name: "Beef Flautas Supreme", reservesHeight: false).frame(width: 300)
        let height = UIHostingController(rootView: title).sizeThatFits(in: CGSize(width: 300, height: 1000)).height
        #expect(height < 30)
    }
}
