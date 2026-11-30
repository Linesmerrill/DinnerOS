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

    // MARK: The next row peeks

    private func rows(_ count: Int, from top: CGFloat = 200, pitch: CGFloat = 62) -> [CGRect] {
        (0..<count).map { CGRect(x: 16, y: top + CGFloat($0) * pitch, width: 48, height: 48) }
    }

    func testTheBottomEdgeIsTheBottomFade() {
        XCTAssertEqual(FadeQAChecks.bottomEdge(covers: covers, screen: screen), 628)
        let bars = covers.filter { !$0.isFade }
        XCTAssertEqual(FadeQAChecks.bottomEdge(covers: bars, screen: screen), 660)
        XCTAssertNil(FadeQAChecks.bottomEdge(covers: [], screen: screen))
    }

    /// The imported recipe on a large iPhone: the eighth row 9 points into the fade.
    func testARowHiddenInTheFadeFails() {
        let list = rows(17)
        let problems = FadeQAChecks.peekProblems(rows: list, fadeTop: list[7].minY - 9, screen: "Recipe")
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(problems[0].contains("7 of 17"), problems[0])
    }

    /// A blank band: the next row starts below the fade's top.
    func testABlankBandAboveTheFadeFails() {
        let list = rows(17)
        XCTAssertEqual(FadeQAChecks.peekProblems(rows: list, fadeTop: list[7].minY - 2, screen: "R").count, 1)
        XCTAssertEqual(FadeQAChecks.peekProblems(rows: list, fadeTop: list[6].maxY + 4, screen: "R").count, 1)
    }

    /// Pine Nuts, 23 points out: passes.
    func testAPeekingRowPasses() {
        let list = rows(13)
        XCTAssertTrue(FadeQAChecks.peekProblems(rows: list, fadeTop: list[8].minY + 23, screen: "R").isEmpty)
    }

    /// A row with only its last few points under the fade reads as whole: fails.
    func testANearlyWholeRowFails() {
        let list = rows(13)
        XCTAssertEqual(FadeQAChecks.peekProblems(rows: list, fadeTop: list[8].maxY - 6, screen: "R").count, 1)
    }

    func testAWholeListPasses() {
        XCTAssertTrue(FadeQAChecks.peekProblems(rows: rows(4), fadeTop: 600, screen: "R").isEmpty)
        XCTAssertTrue(FadeQAChecks.peekProblems(rows: [], fadeTop: 600, screen: "R").isEmpty)
    }
}
