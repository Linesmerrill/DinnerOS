import CoreGraphics
import Testing

@testable import DinnerOS

/// The ingredient list against the bottom bar's fade, wherever it rests: the next row's name
/// shows whole above the fade, the rest of that row under it (Hark's build 123 review, round 11,
/// medium 1: on every device the next row hid in the fade, or a blank band followed the last).
struct IngredientPeekTests {
    /// A recipe page row: a 48-point photo, the name's line ending 24.5 points down, 14 apart.
    private func recipeRows(_ count: Int, from top: CGFloat = 0) -> [IngredientPeek.Row] {
        (0..<count).map { index in
            let rowTop = top + CGFloat(index) * 62
            return IngredientPeek.Row(top: rowTop, nameBottom: rowTop + 24.5, bottom: rowTop + 48)
        }
    }

    /// A shared recipe's row: the name's line, the amount under it, 16 apart.
    private func starterRows(_ count: Int, from top: CGFloat = 0) -> [IngredientPeek.Row] {
        (0..<count).map { index in
            let rowTop = top + CGFloat(index) * 59
            return IngredientPeek.Row(top: rowTop, nameBottom: rowTop + 22, bottom: rowTop + 43)
        }
    }

    // MARK: Reading right

    /// The imported recipe on a small iPhone: the usual fade starts 10 points into the third
    /// row, over its name. That doesn't read right; another height does.
    @Test func aNameUnderTheFadeGetsAFadeBelowIt() {
        let rows = recipeRows(12)
        let barTop = rows[2].top + 10 + IngredientPeek.usualFade
        #expect(!IngredientPeek.reads(rows, fadeTop: barTop - IngredientPeek.usualFade, barTop: barTop))
        let height = IngredientPeek.fadeHeight(rows, barTop: barTop)
        #expect(height != nil)
        if let height {
            #expect(IngredientPeek.fadeRange.contains(height))
            #expect(IngredientPeek.reads(rows, fadeTop: barTop - height, barTop: barTop))
        }
    }

    /// A blank band: the last whole row ends just above the fade and the next is hidden in it.
    @Test func aBlankBandDoesNotReadRight() {
        let rows = recipeRows(12)
        #expect(!IngredientPeek.reads(rows, fadeTop: rows[3].bottom + 2, barTop: rows[3].bottom + 34))
    }

    /// A row whose amount shows above the fade too reads as whole, and the one after is hidden:
    /// Sour Cream's name 12 points above the fade on a large iPhone, Mayonnaise gone.
    @Test func aNearlyWholeRowDoesNotReadRight() {
        let rows = recipeRows(12)
        for fadeTop in [rows[3].nameBottom + 12, rows[3].bottom - 6] {
            #expect(!IngredientPeek.reads(rows, fadeTop: fadeTop, barTop: fadeTop + 32))
        }
    }

    /// The next row's name just above the fade, its amount in it: fine.
    @Test func aPeekingNameReadsRight() {
        let rows = recipeRows(12)
        for clear in [IngredientPeek.nameClear, IngredientPeek.maxNameClear] {
            let fadeTop = rows[4].nameBottom + clear
            #expect(IngredientPeek.reads(rows, fadeTop: fadeTop, barTop: fadeTop + 32))
        }
        let fadeTop = rows[4].nameBottom
        #expect(!IngredientPeek.reads(rows, fadeTop: fadeTop, barTop: fadeTop + 32))
        #expect(!IngredientPeek.reads(rows, fadeTop: fadeTop + 6, barTop: fadeTop + 38))
    }

    /// The shortest fade that reads right: the row cut is the lowest whose name fits above the
    /// bar, and no tall fade lies under it as a blank band (round 11: "10 oz", then 110 px of
    /// white above Add to Library). Row 4's name fits 3 points above the usual fade, but row 5's
    /// fits above a shorter one, so row 5 is cut.
    @Test func theShortestFadeIsChosen() {
        let rows = recipeRows(12)
        let barTop = rows[5].nameBottom + IngredientPeek.nameClear + 20
        let height = IngredientPeek.fadeHeight(rows, barTop: barTop)
        #expect(height != nil)
        if let height {
            #expect(height <= 20.5)
            #expect(IngredientPeek.reads(rows, fadeTop: barTop - height, barTop: barTop))
        }
        // With room for only the shortest fade under row 6's name, it's row 6.
        let lower = rows[6].nameBottom + 2 + IngredientPeek.fadeRange.lowerBound
        #expect((IngredientPeek.fadeHeight(rows, barTop: lower) ?? 99) <= IngredientPeek.fadeRange.lowerBound + 1.5)
    }

    /// A list that ends above the fade, or hasn't started showing above it, has nothing to show.
    @Test func aListEndingOrNotStartedKeepsTheUsualFade() {
        #expect(IngredientPeek.fadeHeight(recipeRows(4), barTop: 600) == IngredientPeek.usualFade)
        #expect(IngredientPeek.fadeHeight(recipeRows(4, from: 700), barTop: 600) == IngredientPeek.usualFade)
        #expect(IngredientPeek.fadeHeight([], barTop: 600) == IngredientPeek.usualFade)
    }

    /// Wherever a recipe page's or a shared recipe's list rests against the bar, to the half
    /// point, some fade height within the range reads right: every screen, bar and stop.
    @Test func everyRestingPlaceGetsAFade() {
        for (name, rows) in [("recipe", recipeRows(17)), ("shared", starterRows(15))] {
            for barTop in stride(from: CGFloat(100), through: 900, by: 0.5) {
                let height = IngredientPeek.fadeHeight(rows, barTop: barTop)
                #expect(height != nil, "\(name) rows, the bar at \(barTop)")
                if let height {
                    #expect(IngredientPeek.fadeRange.contains(height))
                    #expect(IngredientPeek.reads(rows, fadeTop: barTop - height, barTop: barTop))
                }
            }
        }
    }

    // MARK: Moving the stop

    /// Rows far apart (a larger text size, or a list with room between its groups) leave places
    /// where no fade height reads right: the page moves on to the nearest row resting on the
    /// line under the pinned picker where one does.
    @Test func aStopNoFadeFitsMovesToARowThatDoes() {
        var rows: [IngredientPeek.Row] = []
        var top: CGFloat = 0
        for index in 0..<12 {
            let gap: CGFloat = index.isMultiple(of: 3) ? 90 : 14
            rows.append(IngredientPeek.Row(top: top, nameBottom: top + 24.5, bottom: top + 48))
            top += 48 + gap
        }
        let restLine: CGFloat = 0
        let stops = stride(from: CGFloat(200), through: 700, by: 0.5).filter {
            IngredientPeek.fadeHeight(rows, barTop: $0) == nil
        }
        #expect(!stops.isEmpty, "a list where no fade height fits somewhere")
        for barTop in stops {
            let shift = IngredientPeek.restShift(
                rows, barTop: barTop, restLine: restLine, allowed: -400...400, current: false)
            #expect(shift != nil, "the bar at \(barTop)")
            if let shift {
                #expect(rows.contains { abs($0.top - shift - restLine) < 0.01 })
                #expect(IngredientPeek.fadeHeight(rows.map { $0.moved(by: -shift) }, barTop: barTop) != nil)
            }
        }
    }

    /// A stop that reads right stays; a move beyond where the page may go is never made.
    @Test func theStopStaysOrKeepsWithinItsRoom() {
        let rows = recipeRows(12)
        let barTop = rows[4].nameBottom + 3 + IngredientPeek.fadeRange.lowerBound
        #expect(IngredientPeek.restShift(rows, barTop: barTop, restLine: 0, allowed: -100...100) == 0)
        #expect(IngredientPeek.restShift(rows, barTop: barTop, restLine: 0, allowed: 1000...2000) == nil)
    }

    /// A fling past the pinned picker ends with a row's top on the line under it; one heading
    /// for the pin or the page's end is left alone.
    @Test func aFlingEndsOnARow() {
        let rest = IngredientRest(rows: recipeRows(17, from: 500), barTop: 760, restLine: 150, insetTop: 0)
        let target = rest.target(437, floor: 350, reachable: 900)
        #expect(rest.rows.contains { abs($0.top - target - 150) < 0.01 })
        #expect(rest.fadeHeight(scrolled: target) != nil)
        #expect(rest.target(340, floor: 350, reachable: 900) == 340)
        #expect(rest.target(900, floor: 350, reachable: 900) == 900)
    }

    /// The cutting fade: clear at its start, more than half solid a sixth of the way, solid at the
    /// bar, never thinning on the way. A tall one holds at a veil under the bite, near solid only
    /// in its last few points, so there's never a solid band over the list taller than a line.
    @Test func theCuttingFadeBitesAndNeverMakesATallSolidBand() {
        for height in stride(from: CGFloat(12), through: 72, by: 1) {
            let stops = DSEdgeFade.cutStops(height: height)
            #expect(stops.first?.location == 0 && stops.first?.opacity == 0)
            #expect(abs((stops.last?.location ?? 0) - 1) < 0.0001 && abs((stops.last?.opacity ?? 0) - 1) < 0.0001)
            #expect(zip(stops, stops.dropFirst()).allSatisfy { $0.opacity <= $1.opacity && $0.location <= $1.location })
            // More than half solid 6 points in on a tall one, a sixth of the way on a short one.
            let bite = height > DSEdgeFade.cutBite + DSEdgeFade.cutSolid ? 6 : height / 6
            let early = stops.first { $0.location * height >= bite - 0.01 }
            #expect((early?.opacity ?? 0) > 0.5, "height \(height)")
            // Near solid (90%+) only over the last 12 points at most.
            let solidFrom = stops.first { $0.opacity >= 0.9 }.map { $0.location * height } ?? height
            #expect(height - solidFrom <= 12.5, "height \(height)")
        }
    }
}
