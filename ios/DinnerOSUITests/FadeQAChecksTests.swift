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
        XCTAssertEqual(FadeQAChecks.decode("f:1,2,3;x:1,2,3,4"), [])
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
            rows: list, names: names(list), fadeTop: fadeTop, barTop: barTop ?? fadeTop + 32, screen: "Recipe")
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
        let found = problems(list, fadeTop: list[8].minY + 24 + 12)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("reads as whole"), found[0])
        XCTAssertEqual(problems(list, fadeTop: list[8].maxY - 5).count, 1)
    }

    /// The next name just above the fade, the rest of its row in it: passes.
    func testANameJustAboveTheFadePasses() {
        let list = rows(13)
        XCTAssertEqual(problems(list, fadeTop: list[8].minY + 24 + 3), [])
        XCTAssertEqual(problems(list, fadeTop: list[8].minY + 24), [])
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

    /// Round 10's imported recipe: rows spread 69 points apart.
    func testRowsSpreadApartFail() {
        let found = FadeQAChecks.rowHeightProblems(rows: rows(10, pitch: 69), screen: "Recipe")
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].contains("69 pt apart"), found[0])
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
}
