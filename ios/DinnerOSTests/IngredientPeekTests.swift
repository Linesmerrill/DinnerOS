import CoreGraphics
import Testing

@testable import DinnerOS

/// The ingredient list against the bottom bar's fade, wherever it rests: the rows above the cut
/// one whole, the cut row's name whole above the fade and the rest of it going on under it, and
/// nothing of the row after it (Hark's build 123 review, round 12, item 1: a whole-looking row
/// with its amount ghosted, then a nameless sliver of the next photo, on every phone).
struct IngredientPeekTests {
    /// A recipe page row: a 48-point photo, the name's line ending 24.5 points down, 14 apart.
    private let recipeShape = IngredientPeek.Shape(height: 48, nameOffset: 24.5)

    private func recipeRows(_ count: Int, from top: CGFloat = 0, gap: CGFloat = 14) -> [IngredientPeek.Row] {
        IngredientPeek.laidOut(Array(repeating: recipeShape, count: count), rowGap: gap, from: top)
    }

    /// A shared recipe's row: the name's line, the amount under it, 16 apart.
    private func starterRows(_ count: Int, from top: CGFloat = 0) -> [IngredientPeek.Row] {
        IngredientPeek.laidOut(
            Array(repeating: IngredientPeek.Shape(height: 43, nameOffset: 22), count: count), rowGap: 16, from: top)
    }

    /// What a test reading the screen checks (`FadeQAChecks.nextNameProblems`): the next row's
    /// name above the fade, the rows before it whole, and no row after it starting above the bar
    /// (beyond what the fade's last points hide).
    private func readsRight(_ rows: [IngredientPeek.Row], _ fit: IngredientPeek.Fit) -> Bool {
        let sorted = rows.sorted { $0.top < $1.top }
        guard let first = sorted.first,
            first.nameBottom + IngredientPeek.nameClear + IngredientPeek.shortestFade <= fit.barTop
        else { return true }
        guard let next = sorted.firstIndex(where: { $0.bottom > fit.fadeTop + 0.5 }) else { return true }
        guard sorted[next].nameBottom <= fit.fadeTop + 0.01 else { return false }
        // The bar's edge, or the fade's solid part, crosses the next row: it doesn't read whole.
        guard fit.solidFrom <= sorted[next].bottom - IngredientPeek.cutBite + 0.01 else { return false }
        if next + 1 < sorted.count, sorted[next + 1].top < fit.solidFrom - IngredientPeek.hiddenUnder - 0.01 {
            return false
        }
        return true
    }

    // MARK: The fade

    /// The iPad in portrait: the bar's edge across a row's amount. The fade starts under that
    /// row's name, and nothing is solid.
    @Test func theBarAcrossARowsAmountCutsThatRow() {
        let rows = recipeRows(17)
        let fit = IngredientPeek.fit(rows, barTop: rows[5].top + 40)
        #expect(fit.isClean)
        #expect(fit.fadeTop == rows[5].nameBottom + IngredientPeek.nameClear)
        #expect(fit.height == 40 - 24.5 - 1)
        #expect(readsRight(rows, fit))
    }

    /// Round 12's SE at rest: the bar 10 points into Scallions, its name under it. Chicken
    /// Bouillon Base is cut, under its name, and the fade turns solid a little above its bottom,
    /// so its amount goes into the bar and nothing of Scallions shows.
    @Test func aRowShowingOnlyItsTopIsHidden() {
        let rows = recipeRows(17)
        let fit = IngredientPeek.fit(rows, barTop: rows[3].top + 10)
        #expect(fit.fadeTop == rows[2].nameBottom + IngredientPeek.nameClear)
        #expect(fit.solidFrom == rows[2].bottom - IngredientPeek.cutBite)
        #expect(fit.solid == 62 + 10 - 48 + IngredientPeek.cutBite)
        #expect(!fit.isClean)
        #expect(readsRight(rows, fit))
    }

    /// The bar in the gap under a row, or just past the next row's top: the row above is still
    /// cut, the fade solid a little above its bottom. A whole row with its amount ghosted and
    /// nothing under it read as the list's end (round 12).
    @Test func theBarInTheGapStillCutsTheRowAboveIt() {
        let rows = recipeRows(17)
        for barTop in stride(from: rows[2].bottom - IngredientPeek.cutBite, through: rows[3].top + 8, by: 1) {
            let fit = IngredientPeek.fit(rows, barTop: barTop)
            #expect(fit.fadeTop == rows[2].nameBottom + IngredientPeek.nameClear, "bar at \(barTop)")
            #expect(fit.solidFrom == rows[2].bottom - IngredientPeek.cutBite, "bar at \(barTop)")
            #expect(readsRight(rows, fit))
        }
    }

    /// Wherever a list rests against the bar, it reads right, and the fade is never shorter
    /// than the shortest.
    @Test func everyRestingPlaceReadsRight() {
        for (rows, name) in [(recipeRows(17), "recipe"), (starterRows(15), "starter")] {
            for barTop in stride(from: CGFloat(-20), through: rows.last!.bottom + 80, by: 0.5) {
                let fit = IngredientPeek.fit(rows, barTop: barTop)
                #expect(readsRight(rows, fit), "\(name), bar at \(barTop)")
                #expect(fit.solidFrom - fit.fadeTop >= IngredientPeek.shortestFade - 0.01, "\(name), bar at \(barTop)")
                #expect(fit.height <= IngredientPeek.tallestFade, "\(name), bar at \(barTop)")
            }
        }
    }

    /// A list that ends above the usual fade keeps it; so does one that hasn't reached the bar,
    /// solid under a first row that would show only its top.
    @Test func aListEndingOrNotStartedKeepsTheUsualFade() {
        let rows = recipeRows(4)
        #expect(IngredientPeek.fit(rows, barTop: rows[3].bottom + 40) == .usual(barTop: rows[3].bottom + 40))
        #expect(IngredientPeek.fit([], barTop: 500) == .usual(barTop: 500))
        let late = recipeRows(4, from: 490)
        let fit = IngredientPeek.fit(late, barTop: 500)
        #expect(fit.fadeTop == 500 - IngredientPeek.usualFade)
        #expect(fit.solidFrom == 490 + IngredientPeek.hiddenUnder)
        #expect(IngredientPeek.fit(recipeRows(4, from: 498), barTop: 500) == .usual(barTop: 500))
    }

    /// The list's last row with room under it shows whole.
    @Test func theLastRowWithRoomShowsWhole() {
        let rows = recipeRows(4)
        let fit = IngredientPeek.fit(rows, barTop: rows[3].bottom + 20)
        #expect(fit.fadeTop == rows[3].bottom)
        #expect(fit.isClean)
    }

    // MARK: The line under the name

    /// Round 12's SE: "Middle Eastern" ends 10 points into the usual fade; the fade starts
    /// under it instead. A line too near the bar, or clear of the fade, leaves it.
    @Test func theFadeStartsUnderTheLineUnderTheName() {
        let fit = IngredientPeek.Fit.usual(barTop: 512)
        let line: CGFloat = 512 - IngredientPeek.usualFade + 10
        #expect(IngredientPeek.lineToClear([line, 300], in: fit) == line)
        let cleared = IngredientPeek.clearing(fit, lineBottom: line)
        #expect(cleared.fadeTop == line + IngredientPeek.nameClear)
        #expect(cleared.solidFrom == 512)
        #expect(IngredientPeek.lineToClear([509, 300], in: fit) == nil)
        #expect(IngredientPeek.clearing(fit, lineBottom: nil) == fit)
        #expect(IngredientPeek.clearing(fit, lineBottom: 509) == fit)
        // The SE's cuisine, 9 points above the bar: a short fade under it.
        let near = IngredientPeek.clearing(IngredientPeek.Fit.usual(barTop: 502), lineBottom: 493)
        #expect(near.fadeTop == 494)
        #expect(near.height == 8)
    }

    // MARK: Stops

    /// A stop whose fade needs a solid part moves to the nearest row-aligned stop that doesn't.
    @Test func aStopNeedingASolidPartMovesToOneThatDoesnt() {
        let restLine: CGFloat = 150
        // Rows rest on the line with 5 rows and 40 points of the sixth above the bar: clean.
        let barTop = restLine + 5 * 62 + 40
        // Resting 20 points lower, the bar is 20 points into the sixth row, under its name.
        let rows = recipeRows(17, from: restLine + 20)
        #expect(!IngredientPeek.fit(rows, barTop: barTop).isClean)
        let shift = IngredientPeek.restShift(rows, barTop: barTop, restLine: restLine, allowed: -500...500)
        #expect(shift == 20)
        // Where it's clean already, it stays; with no clean stop in reach, nothing.
        #expect(
            IngredientPeek.restShift(
                recipeRows(17, from: restLine), barTop: barTop, restLine: restLine, allowed: -500...500) == 0)
        #expect(IngredientPeek.restShift(rows, barTop: barTop, restLine: restLine, allowed: -10...10) == nil)
        // Never more than about a row: a clean stop further away is left alone.
        #expect(
            IngredientPeek.restShift(
                rows, barTop: barTop, restLine: restLine, allowed: -500...500, maxShift: 15) == nil)
    }

    /// A page let go a little past the picker's pin, a tall row cut by the bar, and no row stop
    /// within reach: it goes back to the pin, where the tab opens clean, rather than resting with
    /// a blank band over the bar (the Duo's imported recipe, build 135 matrix: Chicken Stock
    /// Concentrate on two lines, 64 points blank).
    @Test func aPageJustPastThePinGoesBackToItWhenNoRowStopIsNear() {
        func row(_ top: CGFloat, _ height: CGFloat = 48, name: CGFloat = 21) -> IngredientPeek.Row {
            IngredientPeek.Row(top: top, nameBottom: top + name, bottom: top + height)
        }
        // Where the Duo's page rested, 60 points past the pin, the bar's edge at 502.
        let rows = [
            row(213), row(280), row(364, 82, name: 42), row(481), row(548), row(615), row(682),
        ]
        let barTop: CGFloat = 502
        let restLine: CGFloat = 124
        #expect(IngredientPeek.fit(rows, barTop: barTop).solid > 50)
        // The pin is clean.
        #expect(IngredientPeek.fit(rows.map { $0.moved(by: 60) }, barTop: barTop).isClean)
        // The nearest row stop is 89 points on, too far: before, nothing moved.
        #expect(
            IngredientPeek.restShift(
                rows, barTop: barTop, restLine: restLine, allowed: -60...800, current: false,
                maxShift: IngredientPeek.maxRestShift) == nil)
        #expect(
            IngredientPeek.restShift(
                rows, barTop: barTop, restLine: restLine, allowed: -60...800, current: false,
                maxShift: IngredientPeek.maxRestShift, stops: [-60]) == -60)
        // A stop outside what's allowed or past the farthest move is left alone.
        #expect(
            IngredientPeek.restShift(
                rows, barTop: barTop, restLine: restLine, allowed: -50...800, current: false,
                maxShift: IngredientPeek.maxRestShift, stops: [-60]) == nil)
        #expect(
            IngredientPeek.restShift(
                rows, barTop: barTop, restLine: restLine, allowed: -100...800, current: false,
                maxShift: IngredientPeek.maxRestShift, stops: [-90]) == nil)
    }

    /// A fling past the picker's pin ends with a row resting under the picker where the fade
    /// needs no solid part.
    @Test func aFlingEndsOnACleanStop() {
        let rest = IngredientRest(rows: recipeRows(17, from: 500), barTop: 150 + 5 * 62 + 40, restLine: 150)
        let target = rest.target(437, floor: 0, reachable: 2000)
        #expect(rest.fit(scrolled: target).isClean)
        #expect(rest.rows(scrolled: target).contains { abs($0.top - 150) < 0.01 })
    }

    /// A shared recipe's page comes to rest anywhere: it moves the few points to where a row
    /// rests just under the top bar and the bar's edge crosses a row's amount, unless that cuts
    /// a row at the top bar.
    @Test func aFreePageMovesToACleanStop() {
        let shapes = Array(repeating: IngredientPeek.Shape(height: 43, nameOffset: 22), count: 15)
        let topEdge: CGFloat = 100
        let restLine = topEdge + IngredientPeek.freeRestInset
        // Round 12's large iPhone: the bar through Sesame Oil's name.
        let restSpan: CGFloat = 640
        let gap = IngredientPeek.rowGap(shapes, restSpan: restSpan, usual: IngredientPeek.usualStarterRowGap)
        let barTop = restLine + restSpan
        // Somewhere a drag left it with the fade needing a solid part.
        let start =
            stride(from: CGFloat(1), through: 60, by: 1).first { offset in
                !IngredientPeek.fit(
                    IngredientPeek.laidOut(shapes, rowGap: gap, from: restLine - offset), barTop: barTop
                )
                .isClean
            } ?? 20
        let rows = IngredientPeek.laidOut(shapes, rowGap: gap, from: restLine - start)
        let blocks = rows.map { $0.top...$0.bottom }
        let shift = IngredientPeek.freeShift(
            rows, blocks: blocks, barTop: barTop, topEdge: topEdge, restLine: restLine, allowed: -500...500)
        #expect(shift != nil)
        if let shift {
            #expect(abs(shift) <= IngredientPeek.maxRestShift)
            let moved = rows.map { $0.moved(by: -shift) }
            #expect(IngredientPeek.fit(moved, barTop: barTop).isClean)
            #expect(moved.contains { abs($0.top - restLine) < 0.01 })
        }
        // Something tall over the whole list (a long step) would be cut by the top bar however
        // it moves: it stays.
        let tall = blocks + [CGFloat(-1000)...CGFloat(5000)]
        #expect(
            IngredientPeek.freeShift(
                rows, blocks: tall, barTop: barTop, topEdge: topEdge, restLine: restLine, allowed: -500...500) == nil)
    }

    /// A shared recipe's page that came to rest with the Ingredients heading cut by the top bar
    /// moves to show it whole under the bar, though Add to Library's fade needs no solid part
    /// there (Hark's build 123 review, round 12, item 8: an iPad in landscape).
    @Test func aHeadingCutByTheTopBarComesWhole() {
        let topEdge: CGFloat = 130
        let restLine = topEdge + IngredientPeek.freeRestInset
        let heading: ClosedRange<CGFloat> = (topEdge - 12)...(topEdge + 16)
        let rows = IngredientPeek.laidOut(
            Array(repeating: IngredientPeek.Shape(height: 46, nameOffset: 22), count: 3), rowGap: 16,
            from: heading.upperBound + 16)
        let blocks = [heading] + rows.map { $0.top...$0.bottom }
        // Rows ending well above the bar: no solid part either way.
        let barTop: CGFloat = 900
        #expect(IngredientPeek.fit(rows, barTop: barTop).isClean)
        let shift = IngredientPeek.freeShift(
            rows, blocks: blocks, barTop: barTop, topEdge: topEdge, restLine: restLine, allowed: -500...500)
        #expect(shift.map { abs($0 - (heading.lowerBound - restLine)) < 0.01 } == true)
        // Nothing cut and nothing to fix: it stays.
        let whole = [(restLine)...(restLine + 28)] + rows.map { ($0.top + 20)...($0.bottom + 20) }
        #expect(
            IngredientPeek.freeShift(
                rows.map { $0.moved(by: 20) }, blocks: whole, barTop: barTop, topEdge: topEdge, restLine: restLine,
                allowed: -500...500) == nil)
    }

    /// A long name wraps at the usual size ("Shawarma Seasoning Blend" on an SE): its taller
    /// row keeps its own shape, and the spacing still finds stops with the next name above the fade.
    @Test func aTwoLineNameKeepsItsOwnShape() {
        var shapes = Array(repeating: recipeShape, count: 12)
        shapes[5] = IngredientPeek.Shape(height: 66, nameOffset: 44)
        let settled = IngredientPeek.Shape.settled(shapes)
        #expect(settled[5] == shapes[5])
        #expect(settled[0] == recipeShape)
        for span in stride(from: CGFloat(300), through: 700, by: 25) {
            let gap = IngredientPeek.rowGap(settled, restSpan: span)
            #expect(IngredientPeek.rowGapRange.contains(gap))
        }
        // Closer on both sides of it, by half its extra 18 points each, so the rows after it
        // stand where they would without it and stay in step with the bar.
        let gaps = IngredientPeek.gaps(settled, rowGap: 14)
        #expect(gaps[4] == 5 && gaps[5] == 5)
        #expect(gaps[0] == 14 && gaps[10] == 14)
        let rows = IngredientPeek.laidOut(settled, rowGap: 14, from: 0)
        let plain = IngredientPeek.laidOut(Array(repeating: recipeShape, count: 12), rowGap: 14, from: 0)
        #expect(rows[6].top == plain[6].top)
        #expect(rows[11].top == plain[11].top)
        // Never closer than the least gap.
        #expect(IngredientPeek.gaps(settled, rowGap: 9).allSatisfy { $0 >= IngredientPeek.minRowGap })
    }

    /// A tall row against close rows (an 83-point row with gaps of 10 on an SE, build 133's
    /// matrix): the gaps can't close by its extra 35 points, so they open by what's left of a
    /// whole row instead, and the rows after it stay in step with the bar: no stop needs a solid
    /// band over the bar.
    @Test func aTallRowAgainstCloseRowsMovesTheRestARowOn() {
        var shapes = Array(repeating: recipeShape, count: 12)
        shapes[2] = IngredientPeek.Shape(height: 83, nameOffset: 45.5)
        let settled = IngredientPeek.Shape.settled(shapes)
        let gaps = IngredientPeek.gaps(settled, rowGap: 10)
        #expect(gaps[1] == 21.5 && gaps[2] == 21.5)
        #expect(gaps[0] == 10 && gaps[5] == 10)
        let rows = IngredientPeek.laidOut(settled, rowGap: 10, from: 0)
        let plain = IngredientPeek.laidOut(Array(repeating: recipeShape, count: 12), rowGap: 10, from: 0)
        #expect(rows[3].top == plain[4].top)
        #expect(rows[9].top == plain[10].top)
        // The SE's recipe page, the first row just under the picker and 328 points above the
        // bar: the bar's edge falls on a row's amount, with no solid band (it was 27 points).
        #expect(IngredientPeek.fit(rows, barTop: 328).isClean)
        #expect(IngredientPeek.fit(plain, barTop: 328).isClean)
        // Where gaps do have room, they still close as before.
        let wide = IngredientPeek.gaps(settled, rowGap: 22)
        #expect(wide[1] == 4.5 && wide[2] == 4.5)
    }

    /// With a two-line name in the list, some stops can't be clean: a stop moves to the nearest
    /// one with plainly less solid instead, and never to one with more.
    @Test func withNoCleanStopTheLeastSolidOneIsTaken() {
        var shapes = Array(repeating: recipeShape, count: 14)
        shapes[4] = IngredientPeek.Shape(height: 66, nameOffset: 44)
        let restLine: CGFloat = 100
        var moved = 0
        for span in stride(from: CGFloat(300), through: 420, by: 2) {
            for start in stride(from: CGFloat(0), through: 200, by: 7) {
                let rows = IngredientPeek.laidOut(shapes, rowGap: 14, from: restLine - start)
                let barTop = restLine + span
                let here = IngredientPeek.fit(rows, barTop: barTop).solid
                guard
                    let shift = IngredientPeek.restShift(
                        rows, barTop: barTop, restLine: restLine, allowed: -500...500,
                        maxShift: IngredientPeek.maxRestShift)
                else { continue }
                let there = IngredientPeek.fit(rows.map { $0.moved(by: -shift) }, barTop: barTop).solid
                #expect(there < 0.5 || there < here - IngredientPeek.leastSolidGain, "span \(span) start \(start)")
                if there >= 0.5 { moved += 1 }
            }
        }
        #expect(moved > 0)
    }

    // MARK: Spacing

    /// On every screen height, the row gap puts every stop's bar edge on a row's amount, so no
    /// stop needs a solid part, and the gap stays within its range.
    @Test func theRowGapMakesEveryStopClean() {
        let shapes = Array(repeating: recipeShape, count: 17)
        // From 280 points (four rows and a bit, shorter than any screen's list) up.
        for span in stride(from: CGFloat(280), through: 900, by: 1) {
            let gap = IngredientPeek.rowGap(shapes, restSpan: span)
            #expect(IngredientPeek.rowGapRange.contains(gap))
            #expect(IngredientPeek.restCost(shapes, rowGap: gap, restSpan: span).stops == 0, "span \(span), gap \(gap)")
        }
    }

    /// A stop counts as needing no solid part only with a couple of points to spare either way:
    /// the Duo's names ended half a point lower than reckoned, and a stop that just fit needed
    /// a 45-point solid band.
    @Test func aStopThatJustFitsCountsAsNeedingSolid() {
        let shapes = Array(repeating: recipeShape, count: 17)
        // Six rows 57.5 apart and 33.5 points of the seventh: its name and the shortest fade just fit.
        let span = 6 * 57.5 + 24.5 + IngredientPeek.nameClear + IngredientPeek.shortestFade
        let rows = IngredientPeek.laidOut(shapes, rowGap: 9.5, from: 0)
        #expect(IngredientPeek.fit(rows, barTop: span).isClean)
        #expect(IngredientPeek.restCost(shapes, rowGap: 9.5, restSpan: span).stops > 0)
        #expect(IngredientPeek.restCost(shapes, rowGap: 9.5, restSpan: span + 4).stops == 0)
    }

    /// Where the usual gap already works it's kept: every recipe's rows stand alike.
    @Test func theUsualRowGapIsKeptWhereItWorks() {
        let shapes = Array(repeating: recipeShape, count: 17)
        // 5 rows, then 40 points of the sixth: the bar across its amount.
        #expect(IngredientPeek.rowGap(shapes, restSpan: 5 * 62 + 40) == IngredientPeek.usualRowGap)
        #expect(IngredientPeek.rowGap([], restSpan: 400) == IngredientPeek.usualRowGap)
    }

    /// The space above the list puts the bar's edge on a row's amount as the tab opens, or as
    /// near as its range allows.
    @Test func theListGapFitsTheTabAsItOpens() {
        let shapes = Array(repeating: recipeShape, count: 17)
        var worst: CGFloat = 0
        for span in stride(from: CGFloat(150), through: 900, by: 1) {
            let gap = IngredientPeek.listGap(shapes, rowGap: 14, topSpan: span)
            #expect(IngredientPeek.listGapRange.contains(gap))
            let fit = IngredientPeek.fit(IngredientPeek.laidOut(shapes, rowGap: 14, from: gap), barTop: span)
            worst = max(worst, fit.solid)
        }
        // Within its range the gap can't always do it, but what's left stays under the blank
        // band the UI tests allow (24 points, with the fade's bite).
        #expect(worst <= 20, "worst solid part \(worst)")
        // Clean already: the usual gap.
        #expect(IngredientPeek.listGap(shapes, rowGap: 14, topSpan: 20 + 2 * 62 + 40) == IngredientPeek.usualListGap)
    }

    /// The space above the list goes past `maxListGap` only above the allergens.
    @Test func aWideListGapSplitsAboveTheAllergens() {
        let shapes = Array(repeating: recipeShape, count: 17)
        for span in stride(from: CGFloat(150), through: 700, by: 1) {
            let spacing = IngredientSpacing.make(.init(shapes: shapes, restSpan: 5 * 62 + 40, topSpan: span))
            #expect(spacing.listGap <= IngredientPeek.maxListGap)
            #expect(spacing.headerPad >= 0)
            #expect(spacing.headerPad == 0 || spacing.listGap == IngredientPeek.maxListGap)
            #expect(IngredientPeek.listGapRange.contains(spacing.listGap + spacing.headerPad))
        }
    }

    @Test func spacingInputsRoundToHalfPoints() {
        let inputs = IngredientSpacing.Inputs(
            shapes: [
                .init(height: 48.2, nameOffset: 24.4), .init(height: 48, nameOffset: 24.6),
                .init(height: 48, nameOffset: 30),
            ], restSpan: 327.3, topSpan: 210.74)
        // A name measured a frame behind its row takes the others' place.
        #expect(inputs.shapes == Array(repeating: .init(height: 48, nameOffset: 24.5), count: 3))
        // A taller row (a name on two lines) keeps its own shape.
        let tall = IngredientPeek.Shape.settled([
            .init(height: 48, nameOffset: 24.5), .init(height: 48, nameOffset: 24.5), .init(height: 68, nameOffset: 45),
            .init(height: 48, nameOffset: 23),
        ])
        #expect(tall.map(\.nameOffset) == [24.5, 24.5, 45, 24.5])
        #expect(inputs.restSpan == 327.5)
        #expect(inputs.topSpan == 210.5)
    }

    // MARK: Drawing

    /// The eased fade runs from clear to solid, never going back.
    @Test func theEasedFadeRunsClearToSolid() {
        let stops = DSEdgeFade.stops(eased: true)
        #expect(stops.first?.opacity == 0)
        #expect(stops.last?.opacity == 1)
        #expect(zip(stops, stops.dropFirst()).allSatisfy { $0.opacity <= $1.opacity && $0.location < $1.location })
        #expect(DSEdgeFade.stops(eased: false).map(\.opacity) == [0, 1])
    }
}
