import CoreGraphics
import Testing

@testable import DinnerOS

/// The floating timer tray (issue 5): where a drop or a flick lands, where each corner rests,
/// how tall it may grow, and what VoiceOver offers to move it.
struct TimerTrayTests {
    private let area = CGSize(width: 1000, height: 700)

    @Test func aDropLandsInTheNearestCorner() {
        func land(_ x: CGFloat, _ y: CGFloat) -> TimerTrayCorner {
            TimerTrayCorner.landing(center: CGPoint(x: x, y: y), predicted: CGPoint(x: x, y: y), in: area)
        }
        #expect(land(100, 100) == .topLeading)
        #expect(land(900, 100) == .topTrailing)
        #expect(land(100, 600) == .bottomLeading)
        #expect(land(900, 600) == .bottomTrailing)
        // Just past the middle counts for the far side.
        #expect(land(501, 351) == .bottomTrailing)
        #expect(land(499, 349) == .topLeading)
    }

    @Test func aFlickTowardACornerLandsThere() {
        // Let go in the bottom right, thrown hard up and left: it carries to the top left.
        let thrown = TimerTrayCorner.landing(
            center: CGPoint(x: 600, y: 420), predicted: CGPoint(x: -400, y: -600), in: area)
        #expect(thrown == .topLeading)
        // A small wobble on a slow drop doesn't carry it over the middle.
        let dropped = TimerTrayCorner.landing(
            center: CGPoint(x: 600, y: 420), predicted: CGPoint(x: 560, y: 380), in: area)
        #expect(dropped == .bottomTrailing)
    }

    @Test func eachCornerRestsInsideTheArea() {
        let tray = CGSize(width: 260, height: 150)
        for corner in TimerTrayCorner.allCases {
            let c = corner.center(tray: tray, in: area, inset: 16)
            #expect(c.x - tray.width / 2 >= 16 && c.x + tray.width / 2 <= area.width - 16, "\(corner)")
            #expect(c.y - tray.height / 2 >= 16 && c.y + tray.height / 2 <= area.height - 16, "\(corner)")
            // And a drop where it rests lands back there.
            #expect(TimerTrayCorner.landing(center: c, predicted: c, in: area) == corner)
        }
    }

    @Test func theTrayStopsGrowingAtThreeTimers() {
        let row = TimerTrayFit.rowHeight
        // A big screen: three timers.
        let big = TimerTrayFit.maxHeight(area: CGSize(width: 1200, height: 900))
        #expect(big == TimerTrayFit.height(rows: 3, rowHeight: row))
        // A phone on its side: fewer, but always room for one whole timer.
        let short = TimerTrayFit.maxHeight(area: CGSize(width: 800, height: 330))
        #expect(short >= row)
        #expect(short <= 330 / 2 + row)
    }

    @Test func threeTimersAlwaysShowOnPhonesAndTablets() {
        // Build 150 showed only two where three were running (Merrill, Dec 12): the cap took a
        // third of the screen, and a taller timer (bigger text) left room for two. Every normal
        // screen shows three, at the usual row height and a bit bigger.
        let areas = [
            CGSize(width: 375, height: 600),
            CGSize(width: 430, height: 800),
            CGSize(width: 1180, height: 780),
        ]
        for area in areas {
            for row in [64.0, 72, 80] {
                let rows =
                    (TimerTrayFit.maxHeight(area: area, rowHeight: row) - TimerTrayFit.gap)
                    / (row + TimerTrayFit.gap)
                #expect(rows.rounded() == 3, "\(area) \(row): \(rows) rows")
            }
        }
    }

    @Test func theTrayHoldsOnlyWholeTimers() {
        // Merrill's build 148 review: a timer showed half under the tray's edge.
        for height in stride(from: 200.0, through: 1400, by: 37) {
            for row in [56.0, 64, 80, 120] {
                let cap = TimerTrayFit.maxHeight(area: CGSize(width: 800, height: height), rowHeight: row)
                let rows = (cap - TimerTrayFit.gap) / (row + TimerTrayFit.gap)
                #expect(abs(rows - rows.rounded()) < 0.001, "\(height) \(row): \(rows) rows")
                #expect(rows >= 1 && rows <= 3)
            }
        }
    }

    @Test func moreTimersShowTheTopOfTheNextUnderTheFade() {
        // Build 151: the edge fell between timers, so nothing said a fourth was below. A part of
        // the next one shows, and never half of it, so it reads as more, not a cut timer.
        for row in [56.0, 64, 80, 120] {
            let peek = TimerTrayFit.peek(rowHeight: row)
            #expect(peek >= 20, "\(row): \(peek)")
            #expect(peek < row / 2, "\(row): \(peek)")
        }
    }

    @Test func voiceOverOffersTheOtherThreeCorners() {
        for corner in TimerTrayCorner.allCases {
            #expect(corner.others.count == 3)
            #expect(!corner.others.contains(corner))
        }
        #expect(TimerTrayCorner.topLeading.moveName == "Move to Top Left")
        #expect(TimerTrayCorner.bottomTrailing.moveName == "Move to Bottom Right")
        #expect(TimerTrayCorner.standard == .bottomTrailing)
        // The saved name reads back.
        for corner in TimerTrayCorner.allCases {
            #expect(TimerTrayCorner(rawValue: corner.rawValue) == corner)
        }
    }

    @Test func aTestLaunchStartsTheTrayInItsFirstCornerUnlessItKeepsIt() {
        #expect(TimerTrayCorner.launchResets(environment: ["QA_MARKERS": "1"]))
        #expect(!TimerTrayCorner.launchResets(environment: ["QA_MARKERS": "1", "QA_TIMER_TRAY": "keep"]))
        // Someone using the app keeps their corner.
        #expect(!TimerTrayCorner.launchResets(environment: [:]))
    }

    @Test func aTestCanOpenCookingWithTimersRunning() {
        #expect(QATimerSeed.seedCount(environment: ["QA_MARKERS": "1", "QA_COOK_TIMERS": "25"]) == 25)
        #expect(QATimerSeed.seedCount(environment: ["QA_MARKERS": "1", "QA_COOK_TIMERS": "0"]) == 0)
        #expect(QATimerSeed.seedCount(environment: ["QA_COOK_TIMERS": "25"]) == nil)
        #expect(QATimerSeed.seedCount(environment: ["QA_MARKERS": "1"]) == nil)
    }
}
