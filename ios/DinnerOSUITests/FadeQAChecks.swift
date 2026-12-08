import XCTest

/// Checks that a screen's rows come to rest clear of what the app draws over its scrolling content:
/// the fades at pinned bars' edges, the bars themselves and the tab bar's scrim (Hark's review,
/// build 121 round 2: Sign Out and Delete Account washed out above the tab bar, a recipe's first
/// Nutrition row half under the pinned picker, Add Prices ghosted under the Walmart note).
///
/// The app reports those covers by frame (`QACovers`, with `QA_MARKERS=1`): one element,
/// "qa.covers", whose value lists them in screen points. A row is clear when it's on the screen,
/// overlaps none of them and none of the tab bar, and its pixels are drawn at full strength.
enum FadeQAChecks {
    static let identifier = "qa.covers"
    /// Edges that touch, or overlap by less than this, don't count: a row resting right on a
    /// fade's edge is clear of it.
    static let slack: CGFloat = 1.5
    /// How far a clear row's darkest and lightest pixels differ at least: text on a card differs
    /// by 110 or more, text under half a fade by 60 or less.
    static let drawnContrast = 80

    /// A fade or a pinned bar, where the app reports it.
    struct Cover: Equatable {
        var isFade: Bool
        var frame: CGRect
        /// The solid part of a fade (`s`): it hides like a bar, but on screen it's blank page.
        var isSolid = false
    }

    /// The covers in "f:x,y,w,h;b:x,y,w,h" (`QACovers.encode`: `f` a fade, `b` a bar); anything
    /// else is left out.
    static func decode(_ value: String) -> [Cover] {
        value.split(separator: ";").compactMap { part in
            let pieces = part.split(separator: ":", maxSplits: 1)
            guard pieces.count == 2, ["f", "b", "s"].contains(pieces[0]) else { return nil }
            let numbers = pieces[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 4 else { return nil }
            return Cover(
                isFade: pieces[0] == "f",
                frame: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]),
                isSolid: pieces[0] == "s")
        }
    }

    /// Whether `a` and `b` overlap by more than `slack` each way: edges that touch don't count.
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        return !overlap.isNull && overlap.width > slack && overlap.height > slack
    }

    /// The cover `frame` (what's on screen of a row) rests part way under, or nil when it's
    /// clear: anything in a fade shows washed out, and anything part way under a bar is cut by
    /// its edge. Wholly under bars (a bar's own button, a row scrolled away under it) is fine.
    static func cover(over frame: CGRect, in covers: [Cover]) -> Cover? {
        if let fade = covers.first(where: { $0.isFade && overlaps($0.frame, frame) }) { return fade }
        let bars = covers.filter { !$0.isFade && overlaps($0.frame, frame) }
        guard let bar = bars.first else { return nil }
        let hidden = bars.reduce(CGRect.null) { $0.union($1.frame) }.insetBy(dx: -slack, dy: -slack)
        return hidden.contains(frame) ? nil : bar
    }

    /// The covers the app reports now and the tab bar, or nil when the app reports none (no
    /// `QA_MARKERS=1`).
    @MainActor
    static func covers(_ app: XCUIApplication) -> [Cover]? {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        guard element.exists else { return nil }
        // Only what's across the screen: a bar laid out off it (at the window's corner, in a
        // screen not showing) covers nothing.
        let screen = app.frame
        var covers = decode(element.value as? String ?? "").filter {
            $0.frame.minX >= screen.minX - 1 && $0.frame.maxX <= screen.maxX + 1 && $0.frame.intersects(screen)
        }
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists, !tabBar.frame.isEmpty { covers.append(Cover(isFade: false, frame: tabBar.frame)) }
        return covers
    }

    /// Where the screen is clear for `frame`, top to bottom: under the lowest cover in the top half
    /// and above the highest in the bottom half, counting only covers across the same columns.
    /// iPhone Duo's cover screen keeps its tab bar and buttons in a rail beside the page, and
    /// counting the rail as a bottom bar scrolled a card far too high, cutting the Your Meals
    /// heading in half under the search bar (Hark's build 136 review, item 19).
    static func clearSpan(for frame: CGRect, covers: [Cover], screen: CGRect) -> (top: CGFloat, bottom: CGFloat) {
        let over = covers.filter { $0.frame.minX < frame.maxX - 1 && $0.frame.maxX > frame.minX + 1 }
        let top = over.filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max() ?? screen.minY
        let bottom = over.filter { $0.frame.midY >= screen.midY }.map(\.frame.minY).min() ?? screen.maxY
        return (top, bottom)
    }

    /// Problems with `element` (`what`, for the message) as it rests: it must be wholly on the
    /// screen, clear of every fade and bar, and (given the screenshot) drawn at full strength.
    @MainActor
    static func checkClear(
        _ element: XCUIElement, what: String, in app: XCUIApplication, screen: String, image: QAShotImage? = nil
    ) -> [String] {
        guard element.exists else { return ["\(screen): \(what) isn’t on the screen"] }
        return checkClear(frame: element.frame, what: what, in: app, screen: screen, image: image)
    }

    /// `checkClear` for what's drawn at `frame`.
    @MainActor
    static func checkClear(
        frame: CGRect, what: String, in app: XCUIApplication, screen: String, image: QAShotImage? = nil
    ) -> [String] {
        guard !frame.isEmpty, app.frame.insetBy(dx: -slack, dy: -slack).contains(frame) else {
            return ["\(screen): \(what) is partly off the screen, at \(describe(frame))"]
        }
        guard let covers = covers(app) else {
            return ["\(screen): the app doesn’t report its fades (launch it with QA_MARKERS=1)"]
        }
        log(screen: screen, covers: covers, what: [(what, frame)])
        if let cover = covers.first(where: { overlaps($0.frame, frame) }) {
            return [
                "\(screen): \(what) rests under a \(cover.isFade ? "fade" : "bar"), at \(describe(frame)) "
                    + "(it covers \(describe(cover.frame)))"
            ]
        }
        if let image {
            let range = QAShotCompare.brightnessRange(image, in: frame.insetBy(dx: 0, dy: 1))
            if range < drawnContrast {
                return ["\(screen): \(what) is drawn faded (brightness range \(range), want \(drawnContrast)+)"]
            }
        }
        return []
    }

    /// Scrolls the screen's main list to its end and checks that `element`, its last row, comes
    /// to rest whole and clear of the bottom bars and their fades.
    @MainActor
    static func checkClearAtEnd(
        _ element: XCUIElement, what: String, in app: XCUIApplication, screen: String,
        capture: () -> QAShot
    ) -> [String] {
        scrollToEnd(app, look: capture)
        return checkClear(
            element, what: what, in: app, screen: "\(screen), scrolled to the end", image: capture().image)
    }

    /// Drags the largest scrolling view up until the screen stops changing (the end of the
    /// list), then gives it a moment to settle. `look` takes a screenshot without settling.
    @MainActor
    static func scrollToEnd(_ app: XCUIApplication, maxDrags: Int = 10, look: () -> QAShot) {
        var last = look()
        for _ in 0..<maxDrags {
            let scroll =
                (app.scrollViews.allElementsBoundByIndex + app.collectionViews.allElementsBoundByIndex
                + app.tables.allElementsBoundByIndex)
                .filter { $0.exists && !$0.frame.isEmpty }
                .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            let start = (scroll ?? app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let end = (scroll ?? app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            sleep(2)
            let now = look()
            if now.isSameScreen(as: last) { break }
            last = now
        }
        // A list that came to rest with a row in a fade moves to show it whole.
        sleep(1)
    }

    /// Drags the screen's list so `element` comes to rest just under the bars at the top (and
    /// their fades), the room under it shown whole.
    @MainActor
    static func bringUnderTopBars(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<2 {
            let screen = app.frame
            let top =
                (covers(app) ?? []).filter { $0.frame.midY < screen.midY }.map(\.frame.maxY).max()
                ?? screen.minY + screen.height * 0.15
            let distance = element.frame.minY - (top + 8)
            // Close enough: a short second drag left a row above the card in the bar's fade, and
            // the list moved on to the next row, carrying the card up under the iPad's week bar
            // (the full matrix, build 121 round 2).
            guard abs(distance) > 40 else { return }
            let y = min(max(element.frame.minY, top + 40), screen.maxY - 120)
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: screen.width * 0.5, dy: distance > 0 ? y : max(y + distance, top + 40)))
            let end = start.withOffset(CGVector(dx: 0, dy: -distance))
            // Slow, and held at the end, so the list stops where the drag does.
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(2)
        }
    }

    /// Which covers a check looks at: the ones over the top of the screen (a pinned header, the
    /// tab picker), the ones along the bottom (a bottom bar, the tab bar), or both.
    enum Edges {
        case top, bottom, both

        func includes(_ cover: Cover, screen: CGRect) -> Bool {
            switch self {
            case .both: true
            case .top: cover.frame.midY < screen.midY
            case .bottom: cover.frame.midY >= screen.midY
            }
        }
    }

    /// The text and buttons in `elements` (label and frame) that rest part way under a cover
    /// (`cover(over:in:)`), judged by what of each is on the screen.
    static func halfCovered(
        _ elements: [(label: String, frame: CGRect)], covers: [Cover], screen: CGRect, edges: Edges = .both
    ) -> [(label: String, frame: CGRect, cover: Cover)] {
        let covers = covers.filter { edges.includes($0, screen: screen) }
        return elements.compactMap { element in
            let shown = element.frame.intersection(screen)
            guard !shown.isNull, shown.width > slack, shown.height > slack,
                let over = cover(over: shown, in: covers)
            else { return nil }
            return (element.label, element.frame, over)
        }
    }

    /// Problems on the screen as it rests: any text or button part way under a fade or a pinned
    /// bar (washed out, or cut by the bar's edge) along `edges`.
    @MainActor
    static func checkRest(_ app: XCUIApplication, screen: String, edges: Edges = .both) -> [String] {
        guard let covers = covers(app) else {
            return ["\(screen): the app doesn’t report its fades (launch it with QA_MARKERS=1)"]
        }
        guard let root = try? app.snapshot() else { return [] }
        var elements: [(label: String, frame: CGRect)] = []
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            guard element.elementType == .staticText || element.elementType == .button,
                !element.label.trimmingCharacters(in: .whitespaces).isEmpty
            else { continue }
            elements.append((element.label, element.frame))
        }
        let found = halfCovered(elements, covers: covers, screen: root.frame, edges: edges)
        log(screen: screen, covers: covers, what: found.map { ($0.label, $0.frame) })
        return found.map {
            "\(screen): “\($0.label)” rests part way under a \($0.cover.isFade ? "fade" : "bar"), at "
                + "\(describe($0.frame)) (it covers \(describe($0.cover.frame)))"
        }
    }

    /// How far above the fade's top the next row's name may end, at most: further up, the rest
    /// of that row (its amount) shows above the fade too, so the row reads as whole and the row
    /// after it is the one hidden (Sour Cream whole, then a blank band, on a large iPhone).
    static let maxNameAbove: CGFloat = 8
    /// The shortest fade the app gives the bottom bar (the app's `IngredientPeek.fadeRange`),
    /// and how far a name stays above it: a list whose first name can't clear that hasn't
    /// started showing above the bar.
    static let shortestFade: CGFloat = 16
    static let nameClear: CGFloat = 2

    /// Where the bottom bars start: the top of the lowest-lying fade, else of the bars, along
    /// the bottom half of `screen`. `nil` when nothing covers the bottom.
    static func bottomEdge(covers: [Cover], screen: CGRect) -> CGFloat? {
        let bottom = covers.filter { Edges.bottom.includes($0, screen: screen) }
        return (bottom.filter(\.isFade).map(\.frame.minY).min() ?? bottom.map(\.frame.minY).min())
    }

    /// Where the bottom bars themselves start, under their fades (a fade's solid part counts).
    static func bottomBarTop(covers: [Cover], screen: CGRect) -> CGFloat? {
        covers.filter { !$0.isFade && Edges.bottom.includes($0, screen: screen) }.map(\.frame.minY).min()
    }

    /// Where the bottom bars start, not counting a fade's solid part: what lies between the cut
    /// row and here is page, blank or not.
    static func realBottomBarTop(covers: [Cover], screen: CGRect) -> CGFloat? {
        covers.filter { !$0.isFade && !$0.isSolid && Edges.bottom.includes($0, screen: screen) }.map(\.frame.minY)
            .min()
    }

    /// How much of a row's top may lie under the bottom fade's last points (the app's
    /// `IngredientPeek.hiddenUnder`), where the fade is all but solid, and not show.
    static let hiddenUnder: CGFloat = 4

    /// A list at rest against the bottom bar's fade (`rows`, its rows' frames, `names` and
    /// `amounts`, the frames of their names and amounts, down the screen; `fadeTop`, where the
    /// fade starts; `barTop`, where the bar, or the fade's solid part, starts). Hark's build 123
    /// review, round 12, item 1: a whole-looking row with its amount ghosted, then a sliver of the
    /// next row's photo with no name, so the list looked finished. So:
    /// - the next row (the first that doesn't end above the fade) has its name wholly above the
    ///   fade's top, no more than `maxNameAbove` above it, the rest of it going on in the fade;
    /// - the last whole row's amount ends above the fade's top;
    /// - the bar (or the fade's solid part) starts across the next row, so it plainly goes on;
    /// - nothing of the row after the next one shows above the bar.
    /// Fine when the whole list ends above the fade, or when it hasn't started showing above
    /// the bar.
    static func nextNameProblems(
        rows: [CGRect], names: [CGRect], amounts: [CGRect] = [], fadeTop: CGFloat, barTop: CGFloat?, screen: String
    ) -> [String] {
        let sorted = rows.filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
        func inside(_ row: CGRect, _ frames: [CGRect]) -> CGRect? {
            frames.first { row.insetBy(dx: -1, dy: -1).contains(CGPoint(x: $0.midX, y: $0.midY)) }
        }
        guard let first = sorted.first else { return [] }
        if let barTop, let firstName = inside(first, names), firstName.maxY > barTop - shortestFade - nameClear {
            return []
        }
        guard let nextIndex = sorted.firstIndex(where: { $0.maxY > fadeTop + 0.5 }) else { return [] }
        let next = sorted[nextIndex]
        let said =
            "\(screen): \(nextIndex) of \(sorted.count) rows show whole above the bottom fade (its top at "
            + "\(Int(fadeTop.rounded())))"
        guard let nextName = inside(next, names) else { return ["\(said), and the next row has no name to read"] }
        var problems: [String] = []
        if nextName.maxY > fadeTop + 0.5 {
            problems.append(
                "\(said), and the next row’s name ends \(Int((nextName.maxY - fadeTop).rounded())) pt under the "
                    + "fade’s top: it’s hidden in the fade")
        }
        if fadeTop - nextName.maxY > maxNameAbove {
            problems.append(
                "\(said), and the next row’s name ends \(Int((fadeTop - nextName.maxY).rounded())) pt above the "
                    + "fade’s top (want \(Int(maxNameAbove)) or less): the rest of it shows too, so it reads as whole "
                    + "and the row after it is hidden")
        }
        if nextIndex > 0, let amount = inside(sorted[nextIndex - 1], amounts), amount.maxY > fadeTop + 0.5 {
            problems.append(
                "\(said), and the last whole row’s amount ends \(Int((amount.maxY - fadeTop).rounded())) pt under "
                    + "the fade’s top: it’s ghosted")
        }
        if let barTop, barTop > next.maxY - 1 {
            problems.append(
                "\(said), and the bar starts \(Int((barTop - next.maxY).rounded())) pt under the next row: it reads "
                    + "as whole, its amount ghosted, as if the list ended there")
        }
        if let barTop, nextIndex + 1 < sorted.count, sorted[nextIndex + 1].minY < barTop - hiddenUnder - slack {
            problems.append(
                "\(said), and the row after the next one starts \(Int((barTop - sorted[nextIndex + 1].minY).rounded())) "
                    + "pt above the bar: a sliver of it shows with no name to read")
        }
        return problems
    }

    /// `nextNameProblems` for the screen as it rests, its rows, names and amounts marked
    /// `rowID`, `nameID` and `amountID`, with the fade's top and the bar's read from the app
    /// (`covers`). With `image` (a screenshot of the screen as it rests), also
    /// `blankBandProblems` under the next row's name.
    @MainActor
    static func checkNextName(
        rowID: String, nameID: String, amountID: String = QAMarkers.ingredientAmount, in app: XCUIApplication,
        screen: String, image: QAShotImage? = nil
    ) -> [String] {
        guard let covers = covers(app) else {
            return ["\(screen): the app doesn’t report its fades (launch it with QA_MARKERS=1)"]
        }
        guard let fadeTop = bottomEdge(covers: covers, screen: app.frame) else { return [] }
        let found = frames([rowID, nameID, amountID], in: app)
        let rows = found[rowID] ?? []
        let names = found[nameID] ?? []
        let amounts = found[amountID] ?? []
        let barTop = bottomBarTop(covers: covers, screen: app.frame)
        log(
            screen: screen, covers: covers,
            what: rows.map { ("row", $0) } + names.map { ("name", $0) } + amounts.map { ("amount", $0) })
        var problems = nextNameProblems(
            rows: rows, names: names, amounts: amounts, fadeTop: fadeTop, barTop: barTop, screen: screen)
        // The blank band runs down to the bar itself, through any solid part of the fade: that
        // reads as blank page above the bar (Hark's build 123 review, rounds 9 to 12).
        if let image, let barTop, let realBar = realBottomBarTop(covers: covers, screen: app.frame),
            let name = cutName(rows: rows, names: names, fadeTop: fadeTop, barTop: barTop),
            let left = rows.map(\.minX).min(), let right = rows.map(\.maxX).max()
        {
            problems += blankBandProblems(
                image, columns: left...right, below: name.maxY, barTop: realBar, screen: screen)
        }
        return problems
    }

    /// The lines under a recipe's name (`lines`, its stats, cuisine, or time and servings) at
    /// rest: any that shows above the bar ends above the bottom fade's top, so it reads at full
    /// strength (Hark's build 123 review, round 12, item 2: "20 min · Japanese · Serves 2" under
    /// the fade on a small iPhone, all but gone in dark mode).
    static func metaLineProblems(lines: [CGRect], fadeTop: CGFloat, barTop: CGFloat?, screen: String) -> [String] {
        lines.filter { !$0.isEmpty && $0.minY < (barTop ?? .infinity) - slack && $0.maxY > fadeTop + 0.5 }
            .map {
                "\(screen): the line under the recipe’s name, at \(describe($0)), ends "
                    + "\(Int(($0.maxY - fadeTop).rounded())) pt into the bottom fade (its top at \(Int(fadeTop.rounded())))"
            }
    }

    /// `metaLineProblems` for the screen as it rests (`QAMarkers.metaLine`).
    @MainActor
    static func checkMetaLine(in app: XCUIApplication, screen: String) -> [String] {
        guard let covers = covers(app) else {
            return ["\(screen): the app doesn’t report its fades (launch it with QA_MARKERS=1)"]
        }
        guard let fadeTop = bottomEdge(covers: covers, screen: app.frame) else { return [] }
        let lines = frames(QAMarkers.metaLine, in: app)
        log(screen: screen, covers: covers, what: lines.map { ("line under the name", $0) })
        if lines.isEmpty { return ["\(screen): no line under the recipe’s name to check"] }
        return metaLineProblems(
            lines: lines, fadeTop: fadeTop, barTop: bottomBarTop(covers: covers, screen: app.frame), screen: screen)
    }

    /// The name of the row the bottom fade cuts (`nextNameProblems`'s next row), when the list
    /// goes on past the fade and has started showing above the bar.
    static func cutName(rows: [CGRect], names: [CGRect], fadeTop: CGFloat, barTop: CGFloat) -> CGRect? {
        let sorted = rows.filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
        func name(of row: CGRect) -> CGRect? {
            names.first { row.insetBy(dx: -1, dy: -1).contains(CGPoint(x: $0.midX, y: $0.midY)) }
        }
        guard let first = sorted.first, let firstName = name(of: first),
            firstName.maxY <= barTop - shortestFade - nameClear,
            let next = sorted.first(where: { $0.maxY > fadeTop + 0.5 })
        else { return nil }
        return name(of: next)
    }

    /// A fade's solid part taller than `maxBlankBand`: blank page above the bar, the list looking
    /// cut flat (Hark's build 136 review: Shop's list ended 40 to 100 points above the tab bar).
    static func solidBandProblems(_ covers: [Cover], screen: String) -> [String] {
        covers.filter { $0.isSolid && $0.frame.height > maxBlankBand + slack }.map {
            "\(screen): the fade’s solid part leaves a blank band \(Int($0.frame.height)) pt tall above the bar "
                + "(want \(Int(maxBlankBand)) or less), at \(describe($0.frame))"
        }
    }

    /// The tallest a stretch of nothing may be between the cut row's name and the bar: about a
    /// line of text and the room under it. Taller reads as a blank band, the list looking
    /// finished (Hark's build 123 review, round 11: "10 oz", then 110 px of white above Add to
    /// Library).
    static let maxBlankBand: CGFloat = 24
    /// A line of the screenshot whose lightest and darkest pixels differ by less than this shows
    /// nothing but the background.
    static let blankLineRange = 10

    /// The tallest run of blank lines (`blankLineRange`) in `image` across `columns`, from just
    /// under `below` down to `barTop`, in points.
    static func tallestBlankRun(_ image: QAShotImage, columns: ClosedRange<CGFloat>, below: CGFloat, barTop: CGFloat)
        -> CGFloat
    {
        var tallest: CGFloat = 0
        var run: CGFloat = 0
        var y = below.rounded(.up)
        while y + 1 <= barTop {
            let line = CGRect(x: columns.lowerBound, y: y, width: columns.upperBound - columns.lowerBound, height: 1)
            if QAShotCompare.brightnessRange(image, in: line) < blankLineRange {
                run += 1
                tallest = max(tallest, run)
            } else {
                run = 0
            }
            y += 1
        }
        return tallest
    }

    /// Problems in the screenshot under the cut row's name (`below`): a blank band taller than
    /// `maxBlankBand` before the bar, measured in the pixels, not the frames.
    static func blankBandProblems(
        _ image: QAShotImage, columns: ClosedRange<CGFloat>, below: CGFloat, barTop: CGFloat, screen: String
    ) -> [String] {
        let tallest = tallestBlankRun(image, columns: columns, below: below, barTop: barTop)
        print(
            "QA-INFO: \(screen): \(Int(barTop - below)) pt from the cut row’s name to the bar, its tallest blank \(Int(tallest))"
        )
        guard tallest > maxBlankBand else { return [] }
        return [
            "\(screen): a blank band \(Int(tallest)) pt tall lies between the cut row’s name and the bar (want "
                + "\(Int(maxBlankBand)) or less): the list looks finished"
        ]
    }

    /// The usual ingredient row on a recipe page: its 48-point photo, and 14 points between rows.
    static let ingredientRowHeight: CGFloat = 48
    /// The rows stand 9 to 22 points apart (the app's `IngredientPeek.rowGapRange`), the same on
    /// one screen for every recipe: the page spaces them so the bar's edge falls on a row's
    /// amount (Hark's build 123 review, round 12).
    static let ingredientRowPitch: ClosedRange<CGFloat> = 57...70

    /// The recipe page's ingredient rows (`rows`, down the screen) are the usual height and the
    /// usual distance apart, whatever the recipe (Hark's build 123 review, round 11: the imported
    /// recipe's rows stood further apart than the typed one's). A row with a line more ("Made
    /// with…", "Contains…") is taller; the usual row is the most common one.
    static func rowHeightProblems(rows: [CGRect], screen: String) -> [String] {
        let sorted = rows.filter { !$0.isEmpty }.sorted { $0.minY < $1.minY }
        guard sorted.count > 1 else { return [] }
        func mostCommon(_ values: [CGFloat]) -> CGFloat {
            let counts = Dictionary(grouping: values.map { $0.rounded() }, by: { $0 })
            return counts.max { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }?.key ?? 0
        }
        let height = mostCommon(sorted.map(\.height))
        let usual = sorted.indices.dropLast().filter {
            abs(sorted[$0].height - height) < 1 && abs(sorted[$0 + 1].height - height) < 1
        }
        let pitch = mostCommon(usual.map { sorted[$0 + 1].minY - sorted[$0].minY })
        var problems: [String] = []
        if abs(height - ingredientRowHeight) > 1 {
            problems.append(
                "\(screen): the ingredient rows are \(Int(height)) pt tall, want \(Int(ingredientRowHeight))")
        }
        if !usual.isEmpty, !ingredientRowPitch.contains(pitch) {
            problems.append(
                "\(screen): the ingredient rows are \(Int(pitch)) pt apart, top to top, want "
                    + "\(Int(ingredientRowPitch.lowerBound)) to \(Int(ingredientRowPitch.upperBound))")
        }
        // Every usual row the same distance apart.
        if usual.contains(where: { abs(sorted[$0 + 1].minY - sorted[$0].minY - pitch) > 1 }) {
            problems.append("\(screen): the ingredient rows aren’t evenly spaced")
        }
        print("QA-INFO: \(screen): ingredient rows \(Int(height)) pt tall, \(pitch) pt apart")
        return problems
    }

    /// The frames of the elements marked `identifier`, read from one snapshot of the app: asking
    /// each element for its frame took over 30 seconds for a recipe's ingredients on an SE.
    /// The frames for several identifiers from the same snapshot, so they agree and it's quick.
    @MainActor
    static func frames(_ identifiers: Set<String>, in app: XCUIApplication) -> [String: [CGRect]] {
        guard let root = try? app.snapshot() else { return [:] }
        var frames: [String: [CGRect]] = [:]
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            if identifiers.contains(element.identifier), !element.frame.isEmpty {
                frames[element.identifier, default: []].append(element.frame)
            }
        }
        return frames
    }

    @MainActor
    static func frames(_ identifier: String, in app: XCUIApplication) -> [CGRect] {
        guard let root = try? app.snapshot() else { return [] }
        var frames: [CGRect] = []
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            if element.identifier == identifier, !element.frame.isEmpty { frames.append(element.frame) }
        }
        return frames
    }

    // MARK: Text lines at rest

    /// The marker over a block of text the app reports to its bottom fade (`DSRestText`), labeled
    /// with how it's read: "lines 22.0" (each line, 22 points apart), "head 22.0" (its first line)
    /// or "whole".
    static let restTextID = "rest.text"
    /// The share of a line's height above its letters and below them (the app's
    /// `DSRestText.inkTop`, `inkBottom`); a whole block is read to its edges.
    static let inkTop: CGFloat = 0.05
    static let inkBottom: CGFloat = 0.15
    /// The tallest a fade's solid part may be (the app's `DSRestText.maxSolid`, and the recipe
    /// page's cut row and the room under it).
    static let maxSolid: CGFloat = 112

    /// About how far apart an unmarked text's lines are: body text's 20 to 22 points.
    static let usualPitch: CGFloat = 21

    /// Where the letters of each line in `frame` are that must read whole, down the screen, as
    /// the app reads its block (`label`, its marker's); an unmarked text (`label` nil) is lines
    /// `usualPitch` apart.
    static func heads(frame: CGRect, label: String?) -> [ClosedRange<CGFloat>] {
        let height = frame.height
        guard height > 0.5 else { return [] }
        let parts = (label ?? "lines \(usualPitch)").split(separator: " ")
        let kind = parts.first.map(String.init) ?? "lines"
        if kind == "whole" { return [frame.minY...frame.maxY] }
        guard parts.count > 1, let pitch = Double(parts[1]), pitch > 0.5 else { return [frame.minY...frame.maxY] }
        let count = max(1, Int((height / CGFloat(pitch)).rounded()))
        let line = height / CGFloat(count)
        return (0..<(kind == "head" ? 1 : count)).map { index in
            let top = frame.minY + CGFloat(index) * line
            return (top + line * inkTop)...(top + line - line * inkBottom)
        }
    }

    /// The lines (`lines`: a label, the span of its letters down the screen and its frame across)
    /// that rest part way in a fade's ramp (`ramps`, the fades' frames): a line reads whole above
    /// a fade or lies wholly under its solid part or the bar, never half faded (Hark's build 123
    /// review, round 12: "Cooking Steps" half faded on an iPad, Shop's "Walmart opens here…"
    /// ghosted above the bar).
    static func halfFadedLines(
        _ lines: [(label: String, span: ClosedRange<CGFloat>, across: ClosedRange<CGFloat>)], ramps: [CGRect]
    ) -> [(label: String, span: ClosedRange<CGFloat>, ramp: CGRect)] {
        lines.compactMap { line in
            let ramp = ramps.first { ramp in
                let down = min(line.span.upperBound, ramp.maxY) - max(line.span.lowerBound, ramp.minY)
                let across = min(line.across.upperBound, ramp.maxX) - max(line.across.lowerBound, ramp.minX)
                return down > slack && across > slack
            }
            return ramp.map { (line.label, line.span, $0) }
        }
    }

    /// Problems on the screen as it rests: a line of text part way in a fade along `edges` (the
    /// bottom bar's, by default). Marked blocks (`restTextID`) are read as the app reads them,
    /// other text as lines `usualPitch` apart; text inside an element marked with one of
    /// `skipInside` is left to its own checks (an ingredient row, whose amount goes on under the
    /// fade by design).
    @MainActor
    static func checkTextLines(
        _ app: XCUIApplication, screen: String, edges: Edges = .bottom, skipInside: Set<String> = []
    ) -> [String] {
        guard let covers = covers(app) else {
            return ["\(screen): the app doesn’t report its fades (launch it with QA_MARKERS=1)"]
        }
        guard let root = try? app.snapshot() else { return [] }
        let screenFrame = root.frame
        // A fade wholly under a bar draws nothing on screen (the recipe page's picker, laid out
        // under the bottom bar on the Duo, with its fade over Start Cooking's row).
        let bars = covers.filter { !$0.isFade }.map { $0.frame.insetBy(dx: -slack, dy: -slack) }
        let ramps = covers.filter { $0.isFade && edges.includes($0, screen: screenFrame) }.map(\.frame)
            .filter { ramp in !bars.contains { $0.contains(ramp) } }
        // A fade's solid part hides a line or a row at most, never the page: a solid part over
        // most of Shop's list passed every line check while the shot showed a blank screen.
        let tallSolids = covers.filter { $0.isSolid && $0.frame.height > maxSolid + slack }
            .map {
                "\(screen): a fade’s solid part is \(Int($0.frame.height)) pt tall (want \(Int(maxSolid)) or less), "
                    + "hiding the page under it, at \(describe($0.frame))"
            }
        guard !ramps.isEmpty else { return tallSolids }
        var marked: [(label: String, frame: CGRect)] = []
        var skipped: [CGRect] = []
        var texts: [(label: String, frame: CGRect)] = []
        var stack = [root]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            let frame = element.frame
            guard !frame.isEmpty, frame.intersects(screenFrame) else { continue }
            if element.identifier == restTextID {
                marked.append((element.label, frame))
            } else if skipInside.contains(element.identifier) {
                skipped.append(frame)
            } else if element.elementType == .staticText, !element.label.trimmingCharacters(in: .whitespaces).isEmpty {
                texts.append((element.label, frame))
            }
        }
        func inside(_ frame: CGRect, _ frames: [CGRect]) -> Bool {
            frames.contains { $0.insetBy(dx: -1, dy: -1).contains(frame) }
        }
        let markedFrames = marked.map(\.frame)
        var lines: [(label: String, span: ClosedRange<CGFloat>, across: ClosedRange<CGFloat>)] = []
        for block in marked where !inside(block.frame, skipped) {
            for span in heads(frame: block.frame, label: block.label) {
                lines.append(("a block of text (\(block.label))", span, block.frame.minX...block.frame.maxX))
            }
        }
        for text in texts where !inside(text.frame, markedFrames) && !inside(text.frame, skipped) {
            for span in heads(frame: text.frame, label: nil) {
                lines.append(("“\(text.label.prefix(40))”", span, text.frame.minX...text.frame.maxX))
            }
        }
        let found = halfFadedLines(lines, ramps: ramps)
        log(
            screen: screen, covers: covers,
            what: found.map { ($0.label, CGRect(x: 0, y: $0.span.lowerBound, width: 1, height: $0.span.upperBound - $0.span.lowerBound)) })
        return tallSolids + found.map {
            "\(screen): a line of \($0.label) rests half in a fade, its letters at "
                + "y \(Int($0.span.lowerBound.rounded()))–\(Int($0.span.upperBound.rounded())) "
                + "(the fade \(describe($0.ramp)))"
        }
    }

    /// The covers and the rows looked at, in the test's log, for a look at why a check failed.
    static func log(screen: String, covers: [Cover], what: [(String, CGRect)]) {
        let listed = covers.map { ($0.isFade ? "fade " : $0.isSolid ? "solid " : "bar ") + describe($0.frame) }
        print("QA-FADES: \(screen): covers \(listed.joined(separator: " | "))")
        for (label, frame) in what { print("QA-FADES: \(screen): “\(label)” at \(describe(frame))") }
    }

    static func describe(_ rect: CGRect) -> String {
        "y \(Int(rect.minY.rounded()))–\(Int(rect.maxY.rounded())), x \(Int(rect.minX.rounded()))–\(Int(rect.maxX.rounded()))"
    }
}
