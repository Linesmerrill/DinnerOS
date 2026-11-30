import XCTest

/// The row layout checks' own logic, with no app: the Made check's gap and rows lining up.
final class RowLayoutQAChecksTests: XCTestCase {
    private let green: (UInt8, UInt8, UInt8) = (46, 125, 70)
    private let ink: (UInt8, UInt8, UInt8) = (0, 0, 0)

    /// A white `width` × `height` point screen with `draw` painting rectangles.
    private func screen(
        width: Int = 200, height: Int = 60, _ boxes: [(CGRect, (UInt8, UInt8, UInt8))] = []
    ) -> QAShotImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for (box, color) in boxes {
            for y in Int(box.minY)..<Int(box.maxY) {
                for x in Int(box.minX)..<Int(box.maxX) {
                    let i = (y * width + x) * 4
                    pixels[i] = color.0
                    pixels[i + 1] = color.1
                    pixels[i + 2] = color.2
                }
            }
        }
        return QAShotImage(width: width, height: height, pixels: pixels, cellKept: [], columns: 0, cellMeans: [])
    }

    /// A green photo at the left, the name above, and "✓ Made" at the bottom with `gap` points
    /// between the check and the word ("M a d e", letters a point apart).
    private func madeRow(gap: Int, width: Int = 200) -> QAShotImage {
        var boxes: [(CGRect, (UInt8, UInt8, UInt8))] = [
            (CGRect(x: 0, y: 0, width: 50, height: 60), green),  // the photo
            (CGRect(x: 70, y: 5, width: 100, height: 12), ink),  // the name
            (CGRect(x: 70, y: 40, width: 12, height: 12), green),  // the check
        ]
        for letter in 0..<4 {
            boxes.append((CGRect(x: 82 + gap + letter * 7, y: 42, width: 6, height: 9), green))
        }
        return screen(width: width, boxes)
    }

    func testTheMadeCheckRightByItsWordPasses() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 60)
        XCTAssertEqual(RowLayoutQAChecks.iconWordGap(madeRow(gap: 4), in: rect), 4)
        XCTAssertEqual(RowLayoutQAChecks.madeGapProblems(4, screen: "By Day"), [])
    }

    func testTheMadeCheckFarFromItsWordFails() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 60)
        let gap = RowLayoutQAChecks.iconWordGap(madeRow(gap: 20), in: rect)
        XCTAssertEqual(gap, 20)
        XCTAssertEqual(RowLayoutQAChecks.madeGapProblems(gap, screen: "By Day").count, 1)
    }

    /// A wide iPad row: the word is well inside the row's first third.
    func testAWideRowStillFindsTheMadeLine() {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 60)
        let wide = madeRow(gap: 4, width: 600)
        XCTAssertEqual(RowLayoutQAChecks.iconWordGap(wide, in: rect), 4)
    }

    func testNoMadeLineIsAProblem() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 60)
        XCTAssertNil(RowLayoutQAChecks.iconWordGap(screen(), in: rect))
        XCTAssertEqual(RowLayoutQAChecks.madeGapProblems(nil, screen: "By Day").count, 1)
    }

    /// Rows 20 points tall: an icon (10 wide, centered in a 28-point column at x 20) and words at
    /// x 60, or words alone at x 20.
    private func rows(iconless: Set<Int>) -> (QAShotImage, [CGRect]) {
        var boxes: [(CGRect, (UInt8, UInt8, UInt8))] = []
        var rects: [CGRect] = []
        for row in 0..<3 {
            let y = CGFloat(row * 20)
            rects.append(CGRect(x: 0, y: y, width: 200, height: 20))
            if iconless.contains(row) {
                boxes.append((CGRect(x: 20, y: y + 5, width: 60, height: 10), ink))
            } else {
                boxes.append((CGRect(x: 29, y: y + 5, width: 10, height: 10), green))
                boxes.append((CGRect(x: 60, y: y + 5, width: 60, height: 10), ink))
            }
            // A value on the right, which doesn't count.
            boxes.append((CGRect(x: 160, y: y + 5, width: 30, height: 10), ink))
        }
        return (screen(height: 60, boxes), rects)
    }

    func testRowsThatAllHaveIconsLineUp() {
        let (image, rects) = rows(iconless: [])
        let starts = RowLayoutQAChecks.wordStarts(image, rows: rects)
        XCTAssertEqual(starts, [60, 60, 60])
        XCTAssertEqual(RowLayoutQAChecks.alignmentProblems(starts, names: ["A", "B", "C"], screen: "Account"), [])
    }

    func testARowWithoutAnIconDoesNotLineUp() {
        let (image, rects) = rows(iconless: [1])
        let starts = RowLayoutQAChecks.wordStarts(image, rows: rects)
        XCTAssertEqual(starts[0], 60)
        XCTAssertNotEqual(starts[1], 60)
        XCTAssertEqual(RowLayoutQAChecks.alignmentProblems(starts, names: ["A", "B", "C"], screen: "Account").count, 1)
    }

    func testAFooterOnThePageIsNotACard() {
        // A gray page with a white card from x 16 to 184, rows 0 to 20; the footer below it.
        let image = screen(
            width: 200, height: 40,
            [
                (CGRect(x: 0, y: 0, width: 200, height: 40), (242, 242, 247)),
                (CGRect(x: 16, y: 0, width: 168, height: 20), (255, 255, 255)),
            ])
        XCTAssertTrue(RowLayoutQAChecks.isOnCard(image, CGRect(x: 16, y: 0, width: 168, height: 20)))
        XCTAssertFalse(RowLayoutQAChecks.isOnCard(image, CGRect(x: 16, y: 20, width: 168, height: 20)))
    }
}
