import CoreGraphics
import SwiftUI
import Testing

@testable import DinnerOS

/// The More menu's card opens under its button and stays inside the screen's safe area, the
/// Duo's cover-screen button rail included (build 122, review item 8).
@MainActor
struct DSMenuPopoverTests {
    @Test func theCardLinesUpWithTheButtonsTrailingEdge() {
        // iPhone 17 Pro Max: the button near the top trailing corner.
        let button = CGRect(x: 370, y: 62, width: 36, height: 36)
        #expect(DSMenuPlacement.trailingEdge(anchor: button, containerWidth: 440, trailingInset: 0) == 406)
        #expect(DSMenuPlacement.top(anchor: button, topInset: 0) == 98 + DS.Space.s)
    }

    /// A 60-character meal name made the card as wide as its one-line row and ran it off the
    /// leading edge (issue 13). The card is never wider than the room left of its trailing edge.
    @Test func aLongRowNeverWidensTheCardPastItsRoom() {
        let room = DSMenuPlacement.maxWidth(trailingEdge: 382, leadingInset: 0)
        #expect(room == 382 - DS.Space.s)
        #expect(DSMenuPlacement.cardWidth(ideal: 900, proposed: nil, maxWidth: room) == room)
        #expect(DSMenuPlacement.cardWidth(ideal: 900, proposed: 1000, maxWidth: room) == room)
        #expect(DSMenuPlacement.cardWidth(ideal: 900, proposed: 200, maxWidth: room) == 200)
        // Short rows keep the card as narrow as they are.
        #expect(DSMenuPlacement.cardWidth(ideal: 260, proposed: nil, maxWidth: room) == 260)
        // The card's left edge (trailing edge less its width) stays at or past the leading inset.
        let width = DSMenuPlacement.cardWidth(ideal: 900, proposed: nil, maxWidth: room)
        #expect(382 - width >= DS.Space.s)
    }

    @Test func theCardNeverCrossesTheDuoButtonRail() {
        // The cover screen's frame is 382 wide, and the More button sits in the 84-point rail
        // beyond it (the frame still reports the rail as a trailing inset). The card stops at
        // the content's edge.
        let button = CGRect(x: 405, y: 245, width: 26, height: 26)
        let edge = DSMenuPlacement.trailingEdge(anchor: button, containerWidth: 382, trailingInset: 84)
        #expect(edge == 382 - DS.Space.s)
        // Nothing under a rail button for the card to hang from: it starts at the content's top.
        #expect(DSMenuPlacement.top(anchor: button, topInset: 0, containerWidth: 382) == DS.Space.s)
    }

    @Test func beforeTheButtonIsMeasuredTheCardSitsAtTheTopTrailingMargin() {
        #expect(DSMenuPlacement.trailingEdge(anchor: .zero, containerWidth: 402, trailingInset: 0) == 402 - DS.Space.s)
        #expect(DSMenuPlacement.top(anchor: .zero, topInset: 59) == 59 + DS.Space.s)
    }

    @Test func theCardsWidthLeavesTheLeadingMargin() {
        #expect(DSMenuPlacement.maxWidth(trailingEdge: 300, leadingInset: 0) == 300 - DS.Space.s)
        #expect(DSMenuPlacement.maxWidth(trailingEdge: 300, leadingInset: 84) == 300 - 84 - DS.Space.s)
        #expect(DSMenuPlacement.maxWidth(trailingEdge: 4, leadingInset: 0) == 0)
    }

    @Test func onlyTheDestructiveItemIsRed() {
        let delete = DSMenuItem(title: "Delete Recipe", systemImage: "trash", role: .destructive) {}
        let edit = DSMenuItem(title: "Edit Recipe", systemImage: "pencil") {}
        #expect(delete.isDestructive)
        #expect(!edit.isDestructive)
        #expect(edit.id == "Edit Recipe")
    }

    @Test func theCardStaysBelowTheNavigationBar() {
        // The button in the bar ends 31 points above the content's top: the card starts at it.
        let button = CGRect(x: 370, y: -67, width: 36, height: 36)
        #expect(DSMenuPlacement.top(anchor: button, topInset: 0) == DS.Space.s)
    }

    @Test func aLongMenuScrollsInsideTheSafeArea() {
        // The Duo's cover screen: a card that starts 120 points down on a 678-point screen.
        #expect(
            DSMenuPlacement.maxHeight(top: 120, containerHeight: 678, bottomInset: 20) == 678 - 20 - 120 - DS.Space.s)
        // Never shorter than one row.
        #expect(DSMenuPlacement.maxHeight(top: 670, containerHeight: 678, bottomInset: 20) == DS.Size.tapTarget)
    }

    @Test func aRowCanBeDisabledOrStartAGroup() {
        let plan = DSMenuItem(title: "Plan with Autopilot", systemImage: "sparkles", isDisabled: true) {}
        var past = DSMenuItem(title: "Past Weeks", systemImage: "clock") {}
        #expect(plan.isDisabled)
        #expect(!past.isDisabled)
        #expect(past.group == nil)
        past.group = ""
        #expect(past.group == "")
    }

    /// A Shop line's menu is always wholly on screen: under the line when it fits, else above
    /// it, else as low as it fits, over the line. On a small iPhone "Same As Another Item…" was
    /// cut off above the tab bar (Hark's build 123 review, round 8).
    @Test func aRowsMenuIsWhollyOnScreen() {
        // iPhone SE: room from 80 (under the toolbar) to 667 - 49 - 12 (above the tab bar).
        let roomTop: CGFloat = 80
        let roomBottom: CGFloat = 606
        let s = DS.Space.s
        let high = CGRect(x: 300, y: 140, width: 44, height: 44)
        #expect(
            DSMenuPlacement.flippingTop(anchor: high, cardHeight: 300, roomTop: roomTop, roomBottom: roomBottom)
                == 184 + s)
        let low = CGRect(x: 300, y: 480, width: 44, height: 44)
        #expect(
            DSMenuPlacement.flippingTop(anchor: low, cardHeight: 300, roomTop: roomTop, roomBottom: roomBottom)
                == 480 - s - 300)
        // Too tall for either side of a mid-screen line: as low as it fits, its bottom at the room's.
        let mid = CGRect(x: 300, y: 323, width: 44, height: 44)
        let top = DSMenuPlacement.flippingTop(anchor: mid, cardHeight: 420, roomTop: roomTop, roomBottom: roomBottom)
        #expect(top == roomBottom - 420)
        #expect(top >= roomTop)
        // Taller than the whole room: it starts at the room's top and scrolls.
        #expect(
            DSMenuPlacement.flippingTop(anchor: mid, cardHeight: 700, roomTop: roomTop, roomBottom: roomBottom)
                == roomTop)
        // Every card that fits the room ends inside it, wherever its line is.
        for y in stride(from: CGFloat(60), through: 640, by: 20) {
            for height in [CGFloat(150), 250, 350, 450, 526] {
                let row = CGRect(x: 300, y: y, width: 44, height: 44)
                let t = DSMenuPlacement.flippingTop(
                    anchor: row, cardHeight: height, roomTop: roomTop, roomBottom: roomBottom)
                #expect(t >= roomTop && t + height <= roomBottom, "row at \(y), card \(height)")
            }
        }
    }

    /// A checked row is the choice in effect; two rows with one title tell themselves apart.
    @Test func aCheckedRowAndTwoRowsWithOneTitle() {
        let change = DSMenuItem(title: "Every Recipe", systemImage: "x", isChecked: true, identity: "change|every") {}
        let skip = DSMenuItem(title: "Every Recipe", systemImage: "nosign", identity: "skip|every") {}
        #expect(change.isChecked && !skip.isChecked)
        #expect(change.id != skip.id)
    }
}

/// The Menu's week menu folds Autopilot's rows under one row that opens them in the card's
/// place, so it fits a small iPhone (Hark's build 123 review, round 9).
@MainActor
struct DSMenuSubmenuTests {
    private func autopilotRows() -> [DSMenuItem] {
        var rows = [
            DSMenuItem(title: "Review Suggestions", systemImage: "sparkles") {},
            DSMenuItem(title: "Shuffle the Week", systemImage: "shuffle") {},
            DSMenuItem(title: "Fine-Tune Autopilot", systemImage: "slider.horizontal.3") {},
        ]
        rows[0].group = "Autopilot"
        return rows
    }

    private func menu() -> [DSMenuItem] {
        [
            DSMenuItem(title: "Finalize Week", systemImage: "lock") {},
            .submenu("Autopilot", systemImage: "sparkles", group: "", items: autopilotRows()),
            DSMenuItem(title: "Past Weeks", systemImage: "clock", group: "") {},
        ]
    }

    @Test func theTopLevelShowsOneRowForTheSubmenu() {
        let shown = DSMenuRows.shown(menu(), openSubmenu: nil)
        #expect(shown.map(\.title) == ["Finalize Week", "Autopilot", "Past Weeks"])
        #expect(shown[1].opensSubmenu)
        #expect(!shown[0].opensSubmenu && !shown[2].opensSubmenu)
        #expect(shown[1].group == "")
    }

    @Test func anOpenSubmenuShowsARowBackThenItsRows() {
        let items = menu()
        let shown = DSMenuRows.shown(items, openSubmenu: items[1].id)
        #expect(shown.map(\.title) == ["Autopilot", "Review Suggestions", "Shuffle the Week", "Fine-Tune Autopilot"])
        #expect(shown[0].isBackRow)
        #expect(shown[0].systemImage == "chevron.left")
        // The row back names it, so its first row has a gap over it but no heading.
        #expect(shown[1].group == "")
        #expect(Set(shown.map(\.id)).count == shown.count)
        #expect(shown.dropFirst().allSatisfy { !$0.isBackRow && !$0.opensSubmenu })
    }

    @Test func anUnknownOrPlainRowOpensNothing() {
        let items = menu()
        #expect(DSMenuRows.shown(items, openSubmenu: "nothing").map(\.title) == items.map(\.title))
        #expect(DSMenuRows.shown(items, openSubmenu: items[0].id).map(\.title) == items.map(\.title))
    }
}

/// The solid band under the tab bar goes where the bar is (Hark's review item 10, build 122).
struct TabBarPlacementTests {
    @Test func theBarIsAlongTheTopOnAnIPadWithRoom() {
        #expect(TabBarPlacement.edge(isPad: true, horizontalSizeClass: .regular) == .top)
    }

    @Test func theBarIsAlongTheBottomOnAnIPhoneOrANarrowIPad() {
        #expect(TabBarPlacement.edge(isPad: false, horizontalSizeClass: .compact) == .bottom)
        #expect(TabBarPlacement.edge(isPad: false, horizontalSizeClass: .regular) == .bottom)
        #expect(TabBarPlacement.edge(isPad: true, horizontalSizeClass: .compact) == .bottom)
    }

    /// One band per size class, at the bar's edge; the page itself never moves between branches,
    /// so a size class flip (an iPad going to the background) keeps the tab where it was.
    @Test func theBandShowsOnlyAtTheBarsEdge() {
        #expect(TabBarBacking.shows(edge: .top, isPad: true, horizontalSizeClass: .regular))
        #expect(!TabBarBacking.shows(edge: .bottom, isPad: true, horizontalSizeClass: .regular))
        #expect(TabBarBacking.shows(edge: .bottom, isPad: true, horizontalSizeClass: .compact))
        #expect(!TabBarBacking.shows(edge: .top, isPad: true, horizontalSizeClass: .compact))
        #expect(TabBarBacking.shows(edge: .bottom, isPad: false, horizontalSizeClass: .compact))
    }

    @Test func theScrimIsSolidWhereTheBarBegins() {
        #expect(TabBarScrimLayout.opacity == 1)
        #expect(TabBarScrimLayout.barStops.allSatisfy { $0.opacity == 1 })
    }
}
