import XCTest

/// Checks on how a row's pieces sit, measured from the screenshot's pixels, for rows whose
/// pieces VoiceOver reads as one element (so XCUITest has no frame for each piece).
enum RowLayoutQAChecks {
    /// The most room, in points, between the "Made" check and its word (Hark's build 123 review:
    /// a list row's icon column left it about 20 points off).
    static let madeGapLimit: CGFloat = 8

    /// How far apart, in points, rows' words may start in one card (Hark's build 123 review:
    /// Account's Name and Email started left of Turn On Notifications).
    static let alignmentLimit: CGFloat = 1

    // MARK: The Made check on By Day

    /// The app's green: clearly more green than red or blue, in light and dark.
    static func isTint(_ image: QAShotImage, x: Int, y: Int) -> Bool {
        let p = (y * image.width + x) * 4
        let r = Int(image.pixels[p])
        let g = Int(image.pixels[p + 1])
        let b = Int(image.pixels[p + 2])
        return g - max(r, b) >= 35
    }

    /// Runs of columns where `has` is true, joined across gaps of up to `join` columns.
    static func runs(from minX: Int, to maxX: Int, join: Int, _ has: (Int) -> Bool) -> [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        guard minX < maxX else { return runs }
        for x in minX..<maxX where has(x) {
            if let last = runs.last, x - last.upperBound <= join + 1 {
                runs[runs.count - 1] = last.lowerBound...x
            } else {
                runs.append(x...x)
            }
        }
        return runs
    }

    /// The room, in points, between a green icon and the green word after it on the row's lowest
    /// green line ("✓ Made" under a meal's name). The line is found past the photo, whose own
    /// greens may show beside it. Nil when there's no green line
    /// with an icon and a word.
    static func iconWordGap(_ image: QAShotImage, in rect: CGRect) -> CGFloat? {
        let minX = max(Int(rect.minX.rounded(.up)), 0)
        let maxX = min(Int(rect.maxX.rounded(.down)), image.width)
        let minY = max(Int(rect.minY.rounded(.up)), 0)
        let maxY = min(Int(rect.maxY.rounded(.down)), image.height)
        guard minX < maxX, minY < maxY else { return nil }
        // Past the photo (64 points at most at the usual text size), and never far past it: a
        // wide iPad row's third lay right of the word.
        let pastPhoto = minX + min((maxX - minX) * 3 / 10, 70)
        func lineRow(_ y: Int) -> Bool { (pastPhoto..<maxX).contains { isTint(image, x: $0, y: y) } }
        // The lowest green line, from the bottom up, allowing a blank row or two inside it.
        guard var bottom = (minY..<maxY).reversed().first(where: lineRow) else { return nil }
        var top = bottom
        var blank = 0
        var y = bottom - 1
        while y >= minY, blank <= 2 {
            if lineRow(y) {
                top = y
                blank = 0
            } else {
                blank += 1
            }
            y -= 1
        }
        bottom = min(bottom, maxY - 1)
        let columns = runs(from: minX, to: maxX, join: 2) { x in
            (top...bottom).contains { isTint(image, x: x, y: $0) }
        }
        guard columns.count >= 2 else { return nil }
        let word = columns[columns.count - 1]
        let icon = columns[columns.count - 2]
        return CGFloat(word.lowerBound - icon.upperBound - 1)
    }

    static func madeGapProblems(_ gap: CGFloat?, screen: String) -> [String] {
        guard let gap else { return ["\(screen): couldn’t find the Made check and its word"] }
        return gap > madeGapLimit
            ? ["\(screen): the Made check sits \(Int(gap)) pt from its word (at most \(Int(madeGapLimit)))"] : []
    }

    // MARK: Rows lining up

    /// Whether a point differs from the row's own background: text, an icon, a switch.
    private static func isInk(_ image: QAShotImage, x: Int, y: Int, background: (Int, Int, Int)) -> Bool {
        let p = (y * image.width + x) * 4
        let r = Int(image.pixels[p])
        let g = Int(image.pixels[p + 1])
        let b = Int(image.pixels[p + 2])
        return max(abs(r - background.0), abs(g - background.1), abs(b - background.2)) > 60
    }

    /// Where each row's words start, in points: the first ink past the icon column. The column
    /// ends `iconColumn` + 1 past the leftmost ink of all the rows (a row with no icon starts its
    /// words there; one with an icon starts the icon there or a little right of it). A row with
    /// no icon so has its first ink-past-the-column inside its own words, away from the rows
    /// with icons. Nil for a row with nothing drawn past the column.
    static func wordStarts(_ image: QAShotImage, rows: [CGRect], iconColumn: CGFloat = 28) -> [CGFloat?] {
        struct Row {
            let minX: Int
            let maxX: Int
            let band: ClosedRange<Int>
            let background: (Int, Int, Int)
        }
        let measured: [Row?] = rows.map { rect in
            let minX = max(Int(rect.minX.rounded(.up)) + 4, 0)
            let maxX = min(Int(rect.maxX.rounded(.down)), image.width)
            let midY = Int(rect.midY)
            let band = max(midY - 6, 0)...min(midY + 6, image.height - 1)
            guard minX < maxX, band.lowerBound < band.upperBound else { return nil }
            let p = (midY * image.width + minX) * 4
            let background = (Int(image.pixels[p]), Int(image.pixels[p + 1]), Int(image.pixels[p + 2]))
            return Row(minX: minX, maxX: maxX, band: band, background: background)
        }
        func firstInk(_ row: Row, from x: Int) -> Int? {
            guard x < row.maxX else { return nil }
            return (x..<row.maxX).first { x in
                row.band.contains { isInk(image, x: x, y: $0, background: row.background) }
            }
        }
        let leading = measured.compactMap { $0.flatMap { firstInk($0, from: $0.minX) } }
        guard let left = leading.min() else { return rows.map { _ in nil } }
        let column = left + Int(iconColumn) + 1
        return measured.map { row in row.flatMap { firstInk($0, from: column) }.map { CGFloat($0) } }
    }

    /// Whether a row sits on a card: its background differs from the page's at the screen's left
    /// edge. A section's footer ("Deletes your account…") is listed as a row too, on the page.
    static func isOnCard(_ image: QAShotImage, _ rect: CGRect) -> Bool {
        let y = min(max(Int(rect.midY), 0), image.height - 1)
        let x = min(max(Int(rect.minX.rounded(.up)) + 4, 0), image.width - 1)
        let row = (y * image.width + x) * 4
        let page = (y * image.width + 2) * 4
        return (0..<3).contains { abs(Int(image.pixels[row + $0]) - Int(image.pixels[page + $0])) > 6 }
    }

    static func alignmentProblems(_ starts: [CGFloat?], names: [String], screen: String) -> [String] {
        let found = zip(starts, names).compactMap { start, name in start.map { (name, $0) } }
        guard found.count >= 2, let first = found.map(\.1).min(), let last = found.map(\.1).max() else { return [] }
        guard last - first > alignmentLimit else { return [] }
        let detail = found.map { "\($0.0) at \(Int($0.1))" }.joined(separator: ", ")
        return ["\(screen): the rows’ words don’t start in line (\(detail))"]
    }
}
