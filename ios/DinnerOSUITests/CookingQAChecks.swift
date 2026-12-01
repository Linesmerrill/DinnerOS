import XCTest

/// Checks on the cooking screen that a green test missed on TestFlight 120 (Merrill, Nov 23, iPad
/// in landscape): the recipe's photo and the rows just under the top bar were drawn fully
/// transparent, so the photo was a blank band and rows went missing as the list scrolled, while
/// every element was still there for XCTest. So these look at the pixels too.
enum CookingQAChecks {
    /// How far a row's darkest and lightest pixels must differ for it to count as drawn: text
    /// on the page differs by 150 or more, a blank row by nothing.
    static let drawnContrast = 80
    /// How much a photo's brightness must vary: a photo varies by 30 or more, a blank square
    /// or a flat fill by under 5.
    static let photoSpread = 15.0
    /// Room under the top bar where rows may still be fading as a list comes to rest.
    static let fadeRoom: CGFloat = 40
    /// The most space allowed between the photo and the Ingredients heading under it.
    static let maxGapUnderPhoto: CGFloat = 64

    /// The brightness (0 to 255) of each sampled point in `rect` (points, one pixel each).
    static func brightness(in rect: CGRect, of image: QAShotImage) -> [Int] {
        let box = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !box.isNull, box.width >= 1, box.height >= 1 else { return [] }
        var values: [Int] = []
        for y in stride(from: Int(box.minY), to: Int(box.maxY), by: 2) {
            for x in stride(from: Int(box.minX), to: Int(box.maxX), by: 2) {
                let i = (y * image.width + x) * 4
                let r = Int(image.pixels[i]), g = Int(image.pixels[i + 1]), b = Int(image.pixels[i + 2])
                values.append((r * 299 + g * 587 + b * 114) / 1000)
            }
        }
        return values
    }

    /// Whether anything is drawn in `rect`: text or a check circle against the page.
    static func isDrawn(_ rect: CGRect, in image: QAShotImage) -> Bool {
        let values = brightness(in: rect, of: image)
        guard let low = values.min(), let high = values.max() else { return false }
        return high - low >= drawnContrast
    }

    /// Whether `rect` shows a photo: its brightness varies, as a picture's does.
    static func showsPhoto(_ rect: CGRect, in image: QAShotImage) -> Bool {
        let values = brightness(in: rect.insetBy(dx: 4, dy: 4), of: image).map(Double.init)
        guard values.count > 20 else { return false }
        let mean = values.reduce(0, +) / Double(values.count)
        let spread = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
        return spread >= photoSpread
    }

    /// The recipe's ingredients no row names: a row names an ingredient when its words include
    /// the ingredient's ("1 Lemon zested and quartered" names Lemon, "Lemon Wedges" too).
    static func missing(_ expected: [String], from rows: Set<String>) -> [String] {
        let rowWords = rows.map { words($0) }
        return expected.filter { name in
            let wanted = words(name)
            return !rowWords.contains { row in
                row.indices.contains { start in
                    start + wanted.count <= row.count && Array(row[start..<start + wanted.count]) == wanted
                }
            }
        }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }

    /// The dish's name and its Serves and time line (`CookHeaderIDs` in the app).
    static let titleID = "cook.title"
    static let factsID = "cook.servesAndTime"

    /// The cooking screen names the dish and says how many it serves, and how long it takes,
    /// both on the screen (Hark's build 123 review, round 11: the tacos' shot started at
    /// Ingredients, its name, photo and Serves line scrolled away). Read as it opens, before
    /// anything scrolls, and in any shot that should show them.
    @MainActor
    static func checkHeader(_ app: XCUIApplication, recipe: String, screen: String) -> [String] {
        let title = app.descendants(matching: .any).matching(identifier: titleID).firstMatch
        let facts = app.descendants(matching: .any).matching(identifier: factsID).firstMatch
        _ = facts.waitForExistence(timeout: 5)
        return headerProblems(
            title: title.exists ? (title.label, title.frame) : nil,
            facts: facts.exists ? (facts.label, facts.frame) : nil,
            screen: app.frame, barBottom: barBottom(app), recipe: recipe, name: screen)
    }

    /// The header rules on measured frames, apart from XCTest so they're tested on their own.
    /// The title may sit in the bar (a phone pins it above the tabs); the Serves line is under it.
    static func headerProblems(
        title: (label: String, frame: CGRect)?, facts: (label: String, frame: CGRect)?, screen: CGRect,
        barBottom: CGFloat, recipe: String, name: String
    ) -> [String] {
        var problems: [String] = []
        if let title {
            if title.label != recipe {
                problems.append("\(name): the title reads “\(title.label)”, not “\(recipe)”")
            } else if title.frame.isEmpty || !screen.contains(title.frame) {
                problems.append("\(name): the title “\(recipe)” isn’t on the screen")
            }
        } else {
            problems.append("\(name): no title naming \(recipe)")
        }
        if let facts {
            if !facts.label.hasPrefix("Serves") {
                problems.append("\(name): the line under the title reads “\(facts.label)”, with no Serves")
            } else if facts.frame.isEmpty || facts.frame.minY < barBottom - 1 || facts.frame.maxY > screen.maxY {
                problems.append("\(name): the Serves line isn’t on the screen, at \(facts.frame)")
            }
        } else {
            problems.append("\(name): no Serves line")
        }
        return problems
    }

    /// The cooking screen's top bar and, on a phone, its tab picker: rows scroll under them.
    @MainActor
    static func barBottom(_ app: XCUIApplication) -> CGFloat {
        // The help button is in the top bar, except on iPhone Duo's cover screen, where it's in
        // the rail at the side, halfway down: it says nothing about the top there.
        let help = app.buttons["How the Cooking Screen Works"].firstMatch
        let inTopBar = help.exists && help.frame.minY < app.frame.minY + app.frame.height * 0.15
        var bottom = inTopBar ? help.frame.maxY : app.frame.minY + 60
        let picker = app.segmentedControls.firstMatch
        if picker.exists, picker.frame.minY < app.frame.midY { bottom = max(bottom, picker.frame.maxY) }
        return bottom
    }

    /// The photo at the top of the cooking screen is drawn, with the Ingredients heading right
    /// under it: no blank band (TestFlight 120 drew it invisible). Waits up to `timeout` for it
    /// to load.
    @MainActor
    static func checkPhoto(
        _ app: XCUIApplication, recipe: String, screen: String, timeout: TimeInterval = 15,
        capture: () -> QAShot
    ) -> [String] {
        let marker = app.descendants(matching: .any)[QAMarkers.cookPhoto].firstMatch
        guard marker.waitForExistence(timeout: 10) else {
            return ["\(screen): \(recipe) has a photo, but the cooking screen has no photo"]
        }
        var problems: [String] = []
        let photo = marker.frame
        let heading = app.staticTexts.matching(NSPredicate(format: "label == 'Ingredients'")).allElementsBoundByIndex
            .map(\.frame).filter { $0.minY >= photo.maxY - 1 }.min { $0.minY < $1.minY }
        if let heading, heading.minY - photo.maxY > maxGapUnderPhoto {
            problems.append(
                "\(screen): \(Int(heading.minY - photo.maxY)) points of blank space between the photo and Ingredients")
        }
        let deadline = Date().addingTimeInterval(timeout)
        var shown = false
        repeat {
            if let image = capture().image {
                guard image.width == Int(app.frame.width.rounded()) else {
                    return problems + [
                        "\(screen): the screenshot is \(image.width) wide, the screen \(app.frame.width)"
                    ]
                }
                shown = showsPhoto(photo, in: image)
            }
            if !shown { sleep(1) }
        } while !shown && Date() < deadline
        if !shown {
            problems.append("\(screen): the photo’s place at \(photo.integral) is blank: the photo isn’t showing")
        }
        let placeholder = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label == %@", MenuQAChecks.photoPlaceholder, recipe))
        if placeholder.count > 0 {
            problems.append("\(screen): \(recipe)’s photo shows the no-photo picture")
        }
        return problems
    }

    /// Scrolls the cooking screen's ingredient list from top to bottom (dragging at `column`
    /// across the screen) and fails on any row that's on the list but not drawn where it rests,
    /// clear of the bar, on any of `expected` that no drawn row names, on a step's heading left
    /// faded out under the bar above its rows, and on a last row that isn't whole at the end.
    /// Leaves the list at its true end, its last row whole on screen. `middle` gets the screens on
    /// the way that show the rows the top and the end leave out, numbered from 0: usually one, two
    /// on a short screen (Hark's build 123 review, round 2, item 9: on the SE no shot had the
    /// imported recipe's Step 1 and Step 2 rows). With nothing left out, it gets the screen halfway
    /// down the list: the screen on the way closest to it, or, when none was near (a short list),
    /// the list brought back there before it goes on to its end again.
    @MainActor
    static func checkEveryIngredient(
        _ app: XCUIApplication, expected: [String], screen: String, column: CGFloat,
        middle: ((QAShot, Int) -> Void)? = nil, fadedHeading: ((QAShot) -> Void)? = nil, capture: () -> QAShot
    ) -> [String] {
        var problems: [String] = []
        var seen = Set<String>()
        var blank = Set<String>()
        var faded = Set<String>()
        // Every row the list has, on any screen: each must rest whole in the checked space on
        // some screen, or the check fails (build 121 round 2: drags too long for the Duo's short
        // screen skipped Basil Pesto, and the check passed it by).
        var everyRow = Set<String>()
        var tooTall = Set<String>()
        var previous: QAShotImage?
        // Where the list's last row starts out, and where it is on each screen: how far down the
        // list a screen is.
        var startLast: CGFloat?
        var endLast: CGFloat?
        var onTheWay: [(last: CGFloat, shot: QAShot, shown: Set<String>)] = []
        // Each row by name and place down the list, so the middle shots tell the Step 1 Pepper
        // from the Step 3 Pepper. How far the list moved since the last screen is the middle of
        // how far its rows with a name of their own moved (a phone's list keeps only the rows
        // near the screen, so its last row can't tell).
        var places: [(label: String, y: CGFloat)] = []
        func rowKey(_ label: String, _ y: CGFloat) -> String {
            if let index = places.firstIndex(where: { $0.label == label && abs($0.y - y) < 16 }) {
                return "\(index)"
            }
            places.append((label, y))
            return "\(places.count - 1)"
        }
        var everyKey = Set<String>()
        var moved: CGFloat = 0
        var lastOnce: [String: CGFloat] = [:]
        var lastWhole = false
        // Asked once: each ask is a query of the app, and a long list has hundreds of elements.
        let screenFrame = app.frame
        var space: (top: CGFloat, bottom: CGFloat) = (0, screenFrame.maxY)
        var tallestRow: CGFloat = 0
        // How far the last drag asked the list to move: what it moved when no row with a name of
        // its own is on both screens (the imported recipe's Salt and Pepper under every step).
        var lastDrag: CGFloat = 0
        for _ in 0..<24 {
            let shot = capture()
            guard let image = shot.image else { break }
            let bar = barBottom(app)
            // A list's first row rests right at the end of the fade under the bar: a point or two
            // of rounding there still counts as clear of it.
            let top = bar + fadeRoom - 2
            let bottom = screenFrame.maxY - fadeRoom - 60
            space = (top, bottom)
            // One snapshot of the screen, walked here: asking each row for its frame took
            // minutes on a long list.
            var rows: [(label: String, frame: CGRect)] = []
            var headings: [(label: String, frame: CGRect)] = []
            var stack = (try? app.snapshot()).map { [$0] } ?? []
            while let element = stack.popLast() {
                stack.append(contentsOf: element.children)
                let frame = element.frame
                guard !frame.isEmpty, inColumn(frame, width: screenFrame.width, column: column) else { continue }
                if element.identifier == QAMarkers.cookIngredient {
                    rows.append((element.label, frame))
                } else if element.elementType == .staticText, isHeading(element.label) {
                    headings.append((element.label, frame))
                }
            }
            var once: [String: CGFloat] = [:]
            for (label, group) in Dictionary(grouping: rows, by: \.label) where group.count == 1 {
                once[label] = group[0].frame.minY
            }
            let shifts = once.compactMap { label, y in lastOnce[label].map { $0 - y } }.sorted()
            if !shifts.isEmpty {
                moved += shifts[shifts.count / 2]
            } else if let previous, !QAShotCompare.isSameScreen(image, previous) {
                moved += lastDrag
            }
            lastOnce = once
            for row in rows {
                everyRow.insert(row.label)
                everyKey.insert(rowKey(row.label, row.frame.minY + moved))
                if row.frame.height > bottom - top { tooTall.insert(row.label) }
            }
            // The rows this screen shows whole and drawn.
            var shownHere = Set<String>()
            for row in rows where row.frame.minY >= top && row.frame.maxY <= bottom {
                // A row clear of the bar is drawn at rest, every time: on TestFlight 120 the rows
                // just under the bar were blank after each scroll, and came back only further down.
                if isDrawn(row.frame, in: image) {
                    seen.insert(row.label)
                    shownHere.insert(rowKey(row.label, row.frame.minY + moved))
                } else {
                    blank.insert(row.label)
                }
            }
            // The rows at the end of the list, once it's there, rest lower: drawn there, they're seen.
            for row in rows
            where row.frame.minY >= top && row.frame.maxY > bottom && row.frame.maxY <= screenFrame.maxY - endRoom
                && isDrawn(row.frame, in: image)
            {
                seen.insert(row.label)
                shownHere.insert(rowKey(row.label, row.frame.minY + moved))
            }
            // A heading in the band under the bar is drawn: a heading faded out there left a blank
            // band over its rows with no step named (Hark's review, build 121 round 2, item 4).
            let fadedHere = fadedHeadings(headings, bar: bar, in: image, screen: screenFrame)
            if !fadedHere.isEmpty {
                faded.formUnion(fadedHere)
                fadedHeading?(shot)
                let near = (headings + rows).filter { $0.frame.minY < top + 60 && $0.frame.maxY > bar - 60 }
                    .sorted { $0.frame.minY < $1.frame.minY }
                    .map { "\($0.label.prefix(24)) \(Int($0.frame.minY))-\(Int($0.frame.maxY))" }
                print("QA-NOTE: \(screen): \(fadedHere) faded under the bar at \(Int(bar)): \(near)")
            }
            let last = rows.map(\.frame).max { $0.maxY < $1.maxY }
            if let last {
                if startLast == nil { startLast = last.maxY }
                lastWhole = last.maxY <= screenFrame.maxY - endRoom && isDrawn(last, in: image)
                endLast = last.maxY
                if middle != nil { onTheWay.append((last.maxY, shot, shownHere)) }
            }
            let stopped = previous.map { QAShotCompare.isSameScreen(image, $0) } ?? false
            previous = image
            // At the end only when the list has stopped moving with its last row whole: a list
            // that looked the same after one drag once left Lemon Wedges cut off at the bottom
            // (Hark's review, build 121 round 2, item 5).
            if stopped && lastWhole { break }
            // As far as every row still rests whole in the checked space on some screen, held at the
            // end so the list doesn't coast on: the space less the tallest row on screen and the
            // most the list moves by itself as it settles. A long iPad list takes few drags, and the
            // Duo's short screen skips no row (build 121 round 2).
            // On a phone, the third of a screen at a time that every phone config has passed with;
            // only an iPad, where the 10 minutes ran out, takes the longer drags (build 121 round 2).
            let tallest = rows.map(\.frame.height).filter { $0 < bottom - top }.max() ?? 56
            tallestRow = max(tallestRow, tallest)
            let pad = UIDevice.current.userInterfaceIdiom == .pad
            lastDrag =
                pad ? step(top: top, bottom: bottom, tallest: tallest, screen: screenFrame) : screenFrame.height * 0.33
            drag(app, column: column, by: lastDrag)
            sleep(1)
        }
        for label in everyRow.subtracting(seen).subtracting(blank).subtracting(tooTall).sorted() {
            problems.append("\(screen): the row “\(label)” never rested whole clear of the bar on any screen")
        }
        for label in blank.sorted() {
            problems.append("\(screen): the row “\(label)” is on the list but isn’t drawn")
        }
        for label in faded.sorted() {
            problems.append(
                "\(screen): the heading “\(label)” rests faded out under the bar, a blank band over its rows")
        }
        if !lastWhole {
            problems.append("\(screen): at the end of the list its last row isn’t whole on the screen")
        }
        let gone = missing(expected, from: seen)
        if !gone.isEmpty {
            problems.append(
                "\(screen): the list shows \(expected.count - gone.count) of the recipe’s \(expected.count) "
                    + "ingredients; missing \(gone.joined(separator: ", "))")
        }
        if let middle, startLast != nil, UIDevice.current.userInterfaceIdiom == .pad {
            // On an iPad the middles are set by the list, not by where the drags happened to land:
            // light and dark kept different numbers of them when one mode's drags went further
            // (build 123 round 10). How many, and where, comes from the list's length and the
            // screen, the same in both modes; each is steered to its place and checked there.
            // How far down the list each is, in the points the list moved from the top shot: its
            // rows are built only near the screen, so its last row can't tell (build 123 round 10).
            let stride = middleStride(top: space.top, bottom: space.bottom, tallest: tallestRow)
            var at = moved
            print(
                "QA-NOTE: \(screen): list moved \(Int(moved)) from the top shot, stride \(Int(stride)), "
                    + "middles at \(middleTargets(startLast: moved, endLast: 0, stride: stride).map { Int($0) })")
            var seenRows = onceRows(app, column: column, screen: screenFrame)
            // Top first: each target is how far down the list that shot rests. A drag can land a
            // row's height off (the same in light and dark); what counts is that no two kept shots
            // are too far apart for a row between them to rest whole in one.
            var stops: [CGFloat] = [0]
            for (n, target) in middleTargets(startLast: moved, endLast: 0, stride: stride).reversed().enumerated() {
                at = steer(app, column: column, from: at, to: target, rows: &seenRows, screen: screenFrame)
                stops.append(at)
                middle(capture(), n)
            }
            stops.append(moved)
            for gap in middleGaps(stops, space: space.bottom - space.top - tallestRow) {
                problems.append("\(screen): \(gap)")
            }
            for _ in 0..<3 {
                drag(app, column: column, by: screenFrame.height * 0.5)
                sleep(1)
            }
        } else if let middle, let startLast, let endLast {
            // Halfway from where the last row started to where it ends.
            let target = (startLast + endLast) / 2
            let near = max((startLast - endLast) / 4, 24)
            // Never the top or the end screen: those are shots of their own.
            let between = Array(onTheWay.dropFirst().filter { $0.last > endLast + 1 })
            let ends = onTheWay.filter { $0.last <= endLast + 1 }.reduce(Set<String>()) { $0.union($1.shown) }
            let picks = MenuQAChecks.middlePicks(
                top: onTheWay.first?.shown ?? [], end: ends, onTheWay: between.map(\.shown),
                expected: everyKey.sorted())
            if !picks.indexes.isEmpty {
                for (n, index) in picks.indexes.enumerated() { middle(between[index].shot, n) }
                for key in picks.missing {
                    let label = Int(key).map { places[$0].label } ?? key
                    problems.append("\(screen): no kept shot shows the row “\(label)” whole")
                }
            } else if let best = between.min(by: { abs($0.last - target) < abs($1.last - target) }),
                abs(best.last - target) <= near
            {
                middle(best.shot, 0)
            } else {
                // Back down to halfway, slowly and held so it doesn't coast, then on to the end again.
                let distance = min(target - endLast, screenFrame.height * 0.45)
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: 0.4))
                let to = from.withOffset(CGVector(dx: 0, dy: distance))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
                sleep(1)
                middle(capture(), 0)
                for _ in 0..<2 {
                    drag(app, column: column, by: screenFrame.height * 0.5)
                    sleep(1)
                }
            }
        }
        return problems
    }

    /// How fast the list is dragged: `.slow`, held at the end so it doesn't coast. A faster drag
    /// (1000 px/s) carried the list on past the drag on the phones and skipped rows (build 121
    /// round 2); the longer drags keep the check quick on an iPad.
    static let dragSpeed = XCUIGestureVelocity.slow

    /// The most a list moves by itself as it settles after a drag (`DSRowEdgeFade.restingShift`):
    /// back to show a heading whole, a fade and a heading's height.
    static let settleShift: CGFloat = 32 + 56

    /// How far one drag moves the list: the space where a row is checked (`top` to `bottom`) less
    /// the tallest row and the most the list moves as it settles, so every row rests whole in that
    /// space on some screen. Never shorter than a drag that's taken as a tap.
    static func step(top: CGFloat, bottom: CGFloat, tallest: CGFloat, screen: CGRect) -> CGFloat {
        min(max(bottom - top - tallest - settleShift, 60), screen.height * 0.55)
    }

    /// How far a middle shot may rest from its place: a slow, held drag still settles a few points off.
    static let middleTolerance: CGFloat = 24

    /// How far a middle shot can land from its place and still leave no row unseen: steered drags
    /// fell up to 116 points short on the landscape iPad (build 123 round 10).
    static let landingRoom: CGFloat = 160

    /// How far apart kept shots may be and still show every row whole between them: the checked
    /// space less its tallest row and the room a drag can land off by.
    static func middleStride(top: CGFloat, bottom: CGFloat, tallest: CGFloat) -> CGFloat {
        max(bottom - top - tallest - landingRoom, 60)
    }

    /// Kept shots too far apart, by how far down the list each rests (top, middles, end): a row
    /// between two is whole in one of them only when they're no further apart than `space`, the
    /// checked space less the tallest row.
    static func middleGaps(_ stops: [CGFloat], space: CGFloat) -> [String] {
        zip(stops, stops.dropFirst()).enumerated().compactMap { n, pair in
            let apart = pair.1 - pair.0
            guard apart > space else { return nil }
            let from = n == 0 ? "the top shot" : "middle shot \(n)"
            let to = n == stops.count - 2 ? "the end shot" : "middle shot \(n + 1)"
            return "\(from) and \(to) are \(Int(apart)) points apart, more than the \(Int(space)) a row stays whole in"
        }
    }

    /// Where each middle shot rests: evenly between the top shot (`startLast`) and the end shot
    /// (`endLast`), at least one and no further apart than `stride`.
    static func middleTargets(startLast: CGFloat, endLast: CGFloat, stride: CGFloat) -> [CGFloat] {
        let span = startLast - endLast
        guard span > 0, stride > 0 else { return [] }
        let count = max(1, Int((span / stride).rounded(.up)) - 1)
        return (1...count).map { startLast - span * CGFloat($0) / CGFloat(count + 1) }
    }

    /// The rows the list shows once in the column, by where each rests: what tells how far the
    /// list moved between two looks.
    @MainActor
    static func onceRows(_ app: XCUIApplication, column: CGFloat, screen: CGRect) -> [String: CGFloat] {
        var stack = (try? app.snapshot()).map { [$0] } ?? []
        var rows: [String: [CGFloat]] = [:]
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            let frame = element.frame
            guard element.identifier == QAMarkers.cookIngredient, !frame.isEmpty,
                inColumn(frame, width: screen.width, column: column)
            else { continue }
            rows[element.label, default: []].append(frame.minY)
        }
        return rows.compactMapValues { $0.count == 1 ? $0[0] : nil }
    }

    /// Slow, held drags from `from` points down the list until it rests at `to`; where it ended up.
    @MainActor
    static func steer(
        _ app: XCUIApplication, column: CGFloat, from: CGFloat, to target: CGFloat,
        rows: inout [String: CGFloat], screen: CGRect
    ) -> CGFloat {
        var at = from
        // Close enough stops it: a drag of a few points moved the list a whole row (100 points).
        for _ in 0..<6 where abs(at - target) > middleTolerance {
            let distance = min(abs(at - target), screen.height * 0.3)
            let up = target > at
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: up ? 0.8 : 0.3))
            let to = from.withOffset(CGVector(dx: 0, dy: up ? -distance : distance))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: dragSpeed, thenHoldForDuration: 0.3)
            sleep(1)
            let now = onceRows(app, column: column, screen: screen)
            let shifts = now.compactMap { label, y in rows[label].map { $0 - y } }.sorted()
            rows = now
            // No row with a name of its own on both screens: it moved as far as it was dragged.
            at += shifts.isEmpty ? (up ? distance : -distance) : shifts[shifts.count / 2]
        }
        return at
    }

    /// Drags the list up by `distance` points from low on the screen, held at the end.
    @MainActor
    static func drag(_ app: XCUIApplication, column: CGFloat, by distance: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: 0.8))
        let to = from.withOffset(CGVector(dx: 0, dy: -distance))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: dragSpeed, thenHoldForDuration: 0.3)
    }

    /// The headings resting in the band under the bar (where the list's first row rests) but not
    /// drawn: a heading faded out there left a blank band over its rows with no step named.
    static func fadedHeadings(
        _ headings: [(label: String, frame: CGRect)], bar: CGFloat, in image: QAShotImage, screen: CGRect
    ) -> [String] {
        headings.filter { heading in
            heading.frame.maxY > bar + 4 && heading.frame.minY < bar + fadeRoom
                && !isDrawn(heading.frame.intersection(screen), in: image)
        }.map(\.label)
    }

    /// The same check on the screen as it is, for a list scrolled some other way.
    @MainActor
    static func checkHeadingsShow(_ app: XCUIApplication, screen: String, column: CGFloat, image: QAShotImage?)
        -> [String]
    {
        guard let image else { return [] }
        let screenFrame = app.frame
        var headings: [(label: String, frame: CGRect)] = []
        var stack = (try? app.snapshot()).map { [$0] } ?? []
        while let element = stack.popLast() {
            stack.append(contentsOf: element.children)
            if element.elementType == .staticText, isHeading(element.label),
                inColumn(element.frame, width: screenFrame.width, column: column)
            {
                headings.append((element.label, element.frame))
            }
        }
        return fadedHeadings(headings, bar: barBottom(app), in: image, screen: screenFrame).map {
            "\(screen): the heading “\($0)” rests faded out under the bar, a blank band over its rows"
        }
    }

    /// Whether `frame` is in the part of the screen a drag at `column` scrolls: the left pane on an
    /// iPad (column under half), the whole width on a phone.
    static func inColumn(_ frame: CGRect, width: CGFloat, column: CGFloat) -> Bool {
        column >= 0.5 || frame.maxX <= width * 0.5
    }

    /// Room under the list's last row at its end for it to count as whole on the screen. The list
    /// keeps its own room above the home indicator; a list that comes back at its end to show a
    /// heading whole can leave less than its full end room (an SE's typed list: 23 points).
    static let endRoom: CGFloat = 8

    /// A heading on the cooking screen's ingredient list: Ingredients, Have Ready or a step's.
    static func isHeading(_ label: String) -> Bool {
        label == "Ingredients" || label == "Have Ready"
            || label.range(of: #"^Step \d+$"#, options: .regularExpression) != nil
    }
}

/// The app's QA marker names (DinnerOS/Features/Root/QAMarker.swift), for the tests.
enum QAMarkers {
    static let cookPhoto = "cook.photo"
    static let cookIngredient = "cook.ingredient"
    /// Every ingredient thumbnail, named ("Pine Nuts") (the app's `QAMarkers.ingredientThumb`).
    static let ingredientThumb = "ingredient.thumb"
    /// An ingredient's name and its whole row on the recipe page, and its name on a shared
    /// recipe's page (whose row is "catalogRecipe.ingredient").
    static let ingredientName = "ingredient.name"
    static let ingredientRow = "ingredient.row"
    static let catalogIngredientName = "catalogRecipe.ingredientName"
    /// An ingredient's amount on either recipe page, and a line under a recipe's name there.
    static let ingredientAmount = "ingredient.amount"
    static let metaLine = "recipe.metaLine"
}
