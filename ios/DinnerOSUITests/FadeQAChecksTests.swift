import XCTest

/// The fade checks' own logic, with no app: reading the covers the app reports, and what counts
/// as a row resting part way under one.
final class FadeQAChecksTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 400, height: 800)
    /// A pinned picker and its fade at the top; a bottom bar's fade, the bar and the tab bar.
    private let covers = [
        FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 100, width: 400, height: 50)),
        FadeQAChecks.Cover(isFade: true, frame: CGRect(x: 0, y: 150, width: 400, height: 10)),
        FadeQAChecks.Cover(isFade: true, frame: CGRect(x: 0, y: 628, width: 400, height: 32)),
        FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 660, width: 400, height: 60)),
        FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 720, width: 400, height: 80)),
    ]

    func testTheReportedCoversReadBack() {
        let covers = FadeQAChecks.decode("b:0.0,100.0,400.0,60.0;f:0.0,660.0,400.0,32.5")
        XCTAssertEqual(
            covers,
            [
                FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 100, width: 400, height: 60)),
                FadeQAChecks.Cover(isFade: true, frame: CGRect(x: 0, y: 660, width: 400, height: 32.5)),
            ])
        XCTAssertEqual(FadeQAChecks.decode(""), [])
        // A fade's solid part hides like a bar but is blank page, so the blank band runs through it.
        let solid = FadeQAChecks.decode("f:0,440,400,20;s:0,460,400,40;b:0,500,400,80")
        XCTAssertEqual(solid.map(\.isSolid), [false, true, false])
        XCTAssertEqual(FadeQAChecks.bottomBarTop(covers: solid, screen: screen), 460)
        XCTAssertEqual(FadeQAChecks.realBottomBarTop(covers: solid, screen: screen), 500)
        XCTAssertEqual(FadeQAChecks.decode("f:1,2,3;x:1,2,3,4"), [])
    }

    /// Hark's build 136 review: Shop's list cut flat above the tab bar, a whole row hidden under
    /// the fade's solid part. A line's worth passes; a row's worth is a blank band.
    func testASolidBandTallerThanALineFails() {
        let line = FadeQAChecks.decode("f:0,600,400,4;s:0,604,400,20;b:0,624,400,80")
        XCTAssertEqual(FadeQAChecks.solidBandProblems(line, screen: "Shop"), [])
        let row = FadeQAChecks.decode("f:0,540,400,4;s:0,544,400,80;b:0,624,400,80")
        XCTAssertEqual(FadeQAChecks.solidBandProblems(row, screen: "Shop").count, 1)
    }

    /// iPhone Duo's cover screen: the tab bar is a rail beside the page, so it doesn't bound a
    /// card's room; a bar across the page does.
    func testTheClearSpanCountsOnlyCoversOverTheSameColumns() {
        let duo = CGRect(x: 0, y: 0, width: 466, height: 678)
        let rail = FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 395, y: 443, width: 48, height: 210))
        let search = FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 105, width: 382, height: 47))
        let card = CGRect(x: 16, y: 200, width: 320, height: 400)
        let span = FadeQAChecks.clearSpan(for: card, covers: [rail, search], screen: duo)
        XCTAssertEqual(span.top, 152)
        XCTAssertEqual(span.bottom, 678)
        let bar = FadeQAChecks.Cover(isFade: false, frame: CGRect(x: 0, y: 620, width: 466, height: 58))
        XCTAssertEqual(FadeQAChecks.clearSpan(for: card, covers: [rail, search, bar], screen: duo).bottom, 620)
        XCTAssertEqual(FadeQAChecks.clearSpan(for: card, covers: [], screen: duo).top, 0)
    }

    func testARowClearOfEveryCoverPasses() {
        let rows = [("Calories", CGRect(x: 16, y: 170, width: 368, height: 40))]
        XCTAssertTrue(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen).isEmpty)
    }

    func testARowRestingOnAFadesEdgeIsClear() {
        let rows = [("Calories", CGRect(x: 16, y: 159, width: 368, height: 40))]
        XCTAssertTrue(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen).isEmpty)
    }

    /// The Duo's Nutrition tab: Calories half under the pinned picker's fade.
    func testARowHalfUnderThePickersFadeFails() {
        let rows = [("Calories", CGRect(x: 16, y: 140, width: 368, height: 40))]
        XCTAssertEqual(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen).map(\.label), ["Calories"])
    }

    /// Sign Out washed out above the tab bar.
    func testARowHalfInTheBottomFadeFails() {
        let rows = [("Sign Out", CGRect(x: 16, y: 640, width: 368, height: 44))]
        XCTAssertEqual(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen).map(\.label), ["Sign Out"])
        XCTAssertTrue(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen, edges: .top).isEmpty)
    }

    /// A bar's own buttons, and a row scrolled wholly under bars, aren't resting under a fade.
    func testWhollyUnderABarIsFine() {
        let rows = [
            ("Nutrition", CGRect(x: 300, y: 110, width: 90, height: 32)),
            ("Menu", CGRect(x: 20, y: 730, width: 80, height: 50)),
            ("Open in Walmart", CGRect(x: 16, y: 670, width: 368, height: 44)),
            ("Fat", CGRect(x: 16, y: 60, width: 368, height: 60)),
        ]
        let found = FadeQAChecks.halfCovered(rows, covers: covers, screen: screen)
        // The row going under the picker shows below the bar's edge: cut, so it counts.
        XCTAssertEqual(found.map(\.label), ["Fat"])
    }

    /// Add Prices ghosted: wholly inside the fade above the Walmart note, it still shows faintly.
    func testARowWhollyInsideAFadeFails() {
        let rows = [("Add Prices", CGRect(x: 16, y: 632, width: 368, height: 24))]
        XCTAssertEqual(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen).map(\.label), ["Add Prices"])
    }

    func testOnlyWhatsOnScreenCounts() {
        let rows = [("Delete Account", CGRect(x: 16, y: 790, width: 368, height: 44))]
        XCTAssertTrue(FadeQAChecks.halfCovered(rows, covers: covers, screen: screen).isEmpty)
    }

    func testTheCoverOverARowIsNamed() {
        let frame = CGRect(x: 16, y: 640, width: 368, height: 30)
        XCTAssertEqual(FadeQAChecks.cover(over: frame, in: covers), covers[2])
        XCTAssertNil(FadeQAChecks.cover(over: CGRect(x: 16, y: 300, width: 368, height: 30), in: covers))
    }

    // MARK: The next row's name shows above the bottom fade

    /// Recipe page rows: a 48-point row every 62, its name's line ending 24 points down.
    private func rows(_ count: Int, from top: CGFloat = 200, pitch: CGFloat = 62) -> [CGRect] {
        (0..<count).map { CGRect(x: 16, y: top + CGFloat($0) * pitch, width: 360, height: 48) }
    }

    private func names(_ rows: [CGRect]) -> [CGRect] {
        rows.map { CGRect(x: 76, y: $0.minY + 2, width: 200, height: 22) }
    }

    private func problems(_ list: [CGRect], fadeTop: CGFloat, barTop: CGFloat? = nil) -> [String] {
        FadeQAChecks.nextNameProblems(
            rows: list, names: names(list), fadeTop: fadeTop, barTop: barTop ?? fadeTop + 20, screen: "Recipe")
    }

    func testTheBottomEdgeIsTheBottomFade() {
        XCTAssertEqual(FadeQAChecks.bottomEdge(covers: covers, screen: screen), 628)
        let bars = covers.filter { !$0.isFade }
        XCTAssertEqual(FadeQAChecks.bottomEdge(covers: bars, screen: screen), 660)
        XCTAssertNil(FadeQAChecks.bottomEdge(covers: [], screen: screen))
        XCTAssertEqual(FadeQAChecks.bottomBarTop(covers: covers, screen: screen), 660)
    }

    /// Hark's small iPhone: Chicken Bouillon Base's name in the fade, its row the next one.
    func testANameInTheFadeFails() {
        let list = rows(17)
        let found = problems(list, fadeTop: list[2].minY + 10)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("2 of 17") && found[0].contains("hidden in the fade"), found[0])
    }

    /// A blank band: the last whole row ends just above the fade, the next starts under it.
    func testABlankBandFails() {
        let list = rows(17)
        XCTAssertFalse(problems(list, fadeTop: list[6].maxY + 4).isEmpty)
    }

    /// Round 11's large iPhone: Sour Cream's name 12 points above the fade, its amount above it
    /// too, so it read as whole and Mayonnaise under it was hidden.
    func testANearlyWholeRowFails() {
        let list = rows(13)
        // The bar across the row: only the nearly whole row fails.
        let found = problems(list, fadeTop: list[8].minY + 24 + 12, barTop: list[8].minY + 46)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("reads as whole"), found[0])
        XCTAssertEqual(problems(list, fadeTop: list[8].maxY - 5, barTop: list[8].minY + 46).count, 1)
    }

    /// The next name just above the fade, the rest of its row in it: passes.
    func testANameJustAboveTheFadePasses() {
        let list = rows(13)
        XCTAssertEqual(problems(list, fadeTop: list[8].minY + 24 + 3), [])
        XCTAssertEqual(problems(list, fadeTop: list[8].minY + 24), [])
    }

    private func amounts(_ rows: [CGRect]) -> [CGRect] {
        rows.map { CGRect(x: 76, y: $0.minY + 25, width: 80, height: 20) }
    }

    /// Hark's round 12 small iPhone: Chicken Bouillon Base's name over the fade, its amount in
    /// it, then the top of the Scallions photo above the bar with no name.
    func testASliverOfTheRowAfterFails() {
        let list = rows(17)
        let fadeTop = list[2].minY + 25
        let found = FadeQAChecks.nextNameProblems(
            rows: list, names: names(list), amounts: amounts(list), fadeTop: fadeTop, barTop: list[3].minY + 10,
            screen: "Recipe")
        // The bar under Chicken Bouillon Base, and the sliver of Scallions above it.
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found.contains { $0.contains("sliver") }, found.joined(separator: "\n"))
        XCTAssertTrue(found.contains { $0.contains("as if the list ended") }, found.joined(separator: "\n"))
    }

    /// Round 12's first try: Baby Spinach whole, its amount ghosted, the bar under it after a
    /// blank gap. It read as the list's end.
    func testABarUnderTheNextRowFails() {
        let list = rows(17)
        let found = FadeQAChecks.nextNameProblems(
            rows: list, names: names(list), amounts: amounts(list), fadeTop: list[3].minY + 25,
            barTop: list[3].maxY + 10, screen: "Recipe")
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("as if the list ended"), found[0])
    }

    /// The iPad in portrait: the bar's edge across the cut row's amount, its name above the
    /// fade, the rows before it whole.
    func testTheBarAcrossTheCutRowsAmountPasses() {
        let list = rows(17)
        XCTAssertEqual(
            FadeQAChecks.nextNameProblems(
                rows: list, names: names(list), amounts: amounts(list), fadeTop: list[5].minY + 25,
                barTop: list[5].minY + 40, screen: "Recipe"), [])
    }

    // MARK: The line under the name clear of the fade

    /// Hark's round 12 SE: "Middle Eastern" 10 points into the fade above Pick a Day.
    func testALineUnderTheNameInTheFadeFails() {
        let line = CGRect(x: 16, y: 470, width: 200, height: 20)
        let found = FadeQAChecks.metaLineProblems(lines: [line], fadeTop: 480, barTop: 512, screen: "SE")
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("10 pt into the bottom fade"), found[0])
        XCTAssertEqual(FadeQAChecks.metaLineProblems(lines: [line], fadeTop: 491, barTop: 512, screen: "SE"), [])
        // Wholly under the bar (a tall photo above it): nothing shows, nothing to read.
        let under = CGRect(x: 16, y: 520, width: 200, height: 20)
        XCTAssertEqual(FadeQAChecks.metaLineProblems(lines: [under], fadeTop: 480, barTop: 512, screen: "SE"), [])
    }

    func testAWholeListPasses() {
        XCTAssertEqual(problems(rows(4), fadeTop: 600), [])
        XCTAssertEqual(problems([], fadeTop: 600), [])
    }

    /// A list that hasn't started showing above the bar (its first name under even the shortest
    /// fade) has no next row to show.
    func testAListNotYetShowingPasses() {
        let list = rows(4, from: 640)
        XCTAssertEqual(problems(list, fadeTop: 628, barTop: 660), [])
    }

    // MARK: Every recipe's rows alike

    func testUsualRowsPass() {
        XCTAssertEqual(FadeQAChecks.rowHeightProblems(rows: rows(10), screen: "Recipe"), [])
        // A taller row with "Made with…" under it is left out.
        var list = rows(10)
        list[3].size.height = 72
        for index in 4..<10 { list[index].origin.y += 24 }
        XCTAssertEqual(FadeQAChecks.rowHeightProblems(rows: list, screen: "Recipe"), [])
    }

    /// Rows spread further apart than the page ever spaces them (round 10's imported recipe
    /// stood 69 apart; the page now spaces rows 57 to 70 apart to suit the screen).
    func testRowsSpreadApartFail() {
        let found = FadeQAChecks.rowHeightProblems(rows: rows(10, pitch: 74), screen: "Recipe")
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("74 pt apart"), found[0])
        XCTAssertEqual(FadeQAChecks.rowHeightProblems(rows: rows(10, pitch: 66), screen: "Recipe"), [])
    }

    /// Rows unevenly spaced on one screen fail.
    func testUnevenRowsFail() {
        var list = rows(10)
        for index in 5..<10 { list[index].origin.y += 6 }
        let found = FadeQAChecks.rowHeightProblems(rows: list, screen: "Recipe")
        XCTAssertEqual(found, ["Recipe: the ingredient rows aren’t evenly spaced"])
    }

    // MARK: No blank band under the cut row

    /// A white screen 400 points wide with dark lines (text) at `lines`, each a point tall.
    private func image(height: Int = 800, lines: [Int]) -> QAShotImage {
        var pixels = [UInt8](repeating: 255, count: 400 * height * 4)
        for y in lines where y < height {
            for x in 20..<200 {
                let p = (y * 400 + x) * 4
                pixels[p] = 40
                pixels[p + 1] = 40
                pixels[p + 2] = 40
            }
        }
        return QAShotImage(width: 400, height: height, pixels: pixels, cellKept: [], columns: 0, cellMeans: [])
    }

    /// Round 11's large iPhone starter: "10 oz", then about 37 points of white above Add to
    /// Library.
    func testATallBlankBandFails() {
        let shot = image(lines: Array(735...753))
        XCTAssertEqual(FadeQAChecks.tallestBlankRun(shot, columns: 16...424, below: 734, barTop: 791), 37)
        let found = FadeQAChecks.blankBandProblems(shot, columns: 16...424, below: 734, barTop: 791, screen: "Starter")
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("37 pt"), found[0])
    }

    /// The cut row's amount, the room under it, and the next row showing faintly through the
    /// fade: no stretch of nothing taller than a line.
    func testAVeiledNextRowPasses() {
        let shot = image(lines: Array(735...753) + Array(773...790))
        XCTAssertEqual(FadeQAChecks.tallestBlankRun(shot, columns: 16...424, below: 734, barTop: 791), 19)
        XCTAssertEqual(
            FadeQAChecks.blankBandProblems(shot, columns: 16...424, below: 734, barTop: 791, screen: "Starter"), [])
    }

    func testTheCutNameIsTheNextRowsName() {
        let list = rows(13)
        let fadeTop = list[8].minY + 27
        XCTAssertEqual(
            FadeQAChecks.cutName(rows: list, names: names(list), fadeTop: fadeTop, barTop: fadeTop + 20),
            names(list)[8])
        XCTAssertNil(FadeQAChecks.cutName(rows: rows(4), names: names(rows(4)), fadeTop: 600, barTop: 640))
    }

    /// A marked block is read as the app reads it; an unmarked text as lines about 21 points apart.
    func testTextIsReadLineByLine() {
        let paragraph = CGRect(x: 16, y: 100, width: 300, height: 66)
        let heads = FadeQAChecks.heads(frame: paragraph, label: "lines 22.0")
        XCTAssertEqual(heads.count, 3)
        XCTAssertEqual(heads[1].lowerBound, 122 + 22 * FadeQAChecks.inkTop, accuracy: 0.01)
        XCTAssertEqual(FadeQAChecks.heads(frame: paragraph, label: "head 22.0").count, 1)
        XCTAssertEqual(FadeQAChecks.heads(frame: paragraph, label: "whole"), [100...166])
        XCTAssertEqual(FadeQAChecks.heads(frame: CGRect(x: 0, y: 0, width: 100, height: 42), label: nil).count, 2)
    }

    /// A line whose letters lie part way in a fade's ramp is half faded; one wholly above it or
    /// wholly under it (in its solid part or the bar) isn't, nor one beside it.
    func testALineHalfInAFadeIsFound() {
        let ramp = CGRect(x: 0, y: 600, width: 400, height: 20)
        let across: ClosedRange<CGFloat> = 16...300
        let lines: [(label: String, span: ClosedRange<CGFloat>, across: ClosedRange<CGFloat>)] = [
            ("above", 570...598, across),
            ("half", 590...612, across),
            ("under", 621...640, across),
            ("beside", 590...612, 500...600),
        ]
        XCTAssertEqual(FadeQAChecks.halfFadedLines(lines, ramps: [ramp]).map(\.label), ["half"])
    }
}
