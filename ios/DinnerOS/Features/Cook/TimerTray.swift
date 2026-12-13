import SwiftUI
import UIKit

/// The four places the timer tray can rest (issue 5).
nonisolated enum TimerTrayCorner: String, CaseIterable, Sendable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    static let standard = TimerTrayCorner.bottomTrailing
    static let storageKey = "cook.timerTray.corner"

    /// For the UI tests: a QA launch starts the tray in its first corner, unless it says
    /// `QA_TIMER_TRAY=keep` (to see the corner kept across a relaunch).
    static func launchResets(environment: [String: String]) -> Bool {
        environment["QA_MARKERS"] == "1" && environment["QA_TIMER_TRAY"] != "keep"
    }

    var isTop: Bool { self == .topLeading || self == .topTrailing }
    var isLeading: Bool { self == .topLeading || self == .bottomLeading }

    var alignment: Alignment {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }

    /// What VoiceOver offers to move the tray here.
    var moveName: String {
        switch self {
        case .topLeading: String(localized: "Move to Top Left")
        case .topTrailing: String(localized: "Move to Top Right")
        case .bottomLeading: String(localized: "Move to Bottom Left")
        case .bottomTrailing: String(localized: "Move to Bottom Right")
        }
    }

    init(isTop: Bool, isLeading: Bool) {
        switch (isTop, isLeading) {
        case (true, true): self = .topLeading
        case (true, false): self = .topTrailing
        case (false, true): self = .bottomLeading
        case (false, false): self = .bottomTrailing
        }
    }

    /// Where a tray let go at `center` (in an area of `size`) comes to rest: the nearest corner,
    /// after the flick's carry (`predicted` is where the finger's speed would take the center).
    static func landing(center: CGPoint, predicted: CGPoint, in size: CGSize) -> TimerTrayCorner {
        // A flick carries about a third of the way its speed would take it, so a short quick
        // throw toward a corner lands there, and a slow drop stays where it's let go.
        let x = center.x + (predicted.x - center.x) / 3
        let y = center.y + (predicted.y - center.y) / 3
        return TimerTrayCorner(isTop: y < size.height / 2, isLeading: x < size.width / 2)
    }

    /// The tray's center resting here, for a tray of `tray` size in an area of `area`, `inset`
    /// from its edges.
    func center(tray: CGSize, in area: CGSize, inset: CGFloat) -> CGPoint {
        CGPoint(
            x: isLeading ? inset + tray.width / 2 : area.width - inset - tray.width / 2,
            y: isTop ? inset + tray.height / 2 : area.height - inset - tray.height / 2)
    }

    /// The other three, for VoiceOver's move actions.
    var others: [TimerTrayCorner] { Self.allCases.filter { $0 != self } }
}

/// How tall the tray may grow before its list scrolls: about three timers, and never more than a
/// third of the space it floats over (a phone on its side gets about one and a half).
nonisolated enum TimerTrayFit {
    static let rowHeight: CGFloat = 64
    /// The room around the timers and between them: the same, so they sit evenly.
    static let gap = DS.Space.s

    /// The most timers the tray shows at once; the rest scroll.
    static let mostRows = 3

    /// The tallest the tray gets, cut to whole timers so none shows half under the edge
    /// (Merrill's build 148 review). Three whole timers whenever they fit in under half the
    /// space; fewer only where that's too tall (a phone on its side), and never none. Build 150
    /// took a third of the space, which at larger text sizes left room for only two (Merrill,
    /// Dec 12). Whatever doesn't show scrolls.
    static func maxHeight(area: CGSize, rowHeight: CGFloat = rowHeight) -> CGFloat {
        let room = area.height * 0.5
        let fit = Int(((room - gap) / (rowHeight + gap)).rounded(.down))
        let rows = min(mostRows, max(1, fit))
        return min(height(rows: rows, rowHeight: rowHeight), max(area.height, 0))
    }

    static func height(rows: Int, rowHeight: CGFloat = rowHeight) -> CGFloat {
        CGFloat(rows) * rowHeight + CGFloat(rows + 1) * gap
    }

    /// How much of the next timer shows, fading out, under the whole ones when the list scrolls:
    /// the edge falls between timers, so without it nothing said there were more (Merrill's
    /// build 151, Dec 12).
    static func peek(rowHeight: CGFloat = rowHeight) -> CGFloat { (rowHeight * 0.4).rounded() }
}

/// The running timers, floating above the recipe in a corner (issue 5): adding or stopping a
/// timer never moves or resizes anything under it. It grows with each timer up to a cap, then its
/// list scrolls. Press and hold it, drag, and let go: it springs to the nearest corner, and stays
/// there next time.
struct TimerTray: View {
    let timers: CookTimers

    @AppStorage(TimerTrayCorner.storageKey) private var cornerName = TimerTrayCorner.standard.rawValue
    @State private var drag: CGSize = .zero
    @State private var lifted = false
    @State private var traySize: CGSize = .zero
    @State private var listHeight: CGFloat = 0
    /// How far the list is scrolled, and how much lies past each edge, for the soft fade.
    @State private var hiddenAbove: CGFloat = 0
    @State private var hiddenBelow: CGFloat = 0
    /// Each timer's height as drawn; the shortest (a closed one) sets how many fit whole.
    @State private var heights: [UUID: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let id = "cook.timerTray"
    private static let inset = DS.Space.l

    private var rowHeight: CGFloat { heights.values.filter { $0 > 0 }.min() ?? TimerTrayFit.rowHeight }
    private var fade: CGFloat { TimerTrayFit.peek(rowHeight: rowHeight) + TimerTrayFit.gap }

    private var corner: TimerTrayCorner { TimerTrayCorner(rawValue: cornerName) ?? .standard }

    var body: some View {
        GeometryReader { geometry in
            let area = geometry.size
            ZStack(alignment: corner.alignment) {
                Color.clear.allowsHitTesting(false)
                if !timers.timers.isEmpty {
                    tray(
                        cap: TimerTrayFit.maxHeight(
                            area: CGSize(width: area.width, height: area.height - Self.inset * 2),
                            rowHeight: rowHeight)
                    )
                    .onChange(of: timers.timers.map(\.id)) { _, ids in
                        heights = heights.filter { ids.contains($0.key) }
                    }
                    .onGeometryChange(for: CGSize.self) {
                        $0.size
                    } action: {
                        traySize = $0
                    }
                    .offset(drag)
                    .simultaneousGesture(move(in: area))
                    .padding(Self.inset)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: corner.unitPoint)))
                }
            }
            .frame(width: area.width, height: area.height)
            .qaMarker(Self.id + ".corner", label: corner.rawValue, isShown: !timers.timers.isEmpty)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: timers.timers.count)
    }

    private func tray(cap: CGFloat) -> some View {
        ScrollView(.vertical) {
            // Soonest first, re-sorted each second as paused ones fall behind.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: TimerTrayFit.gap) {
                    ForEach(timers.ordered(at: context.date)) { timer in
                        // Each fills the tray, so all are as wide as the widest (Merrill's build
                        // 148 review).
                        CookTimerChip(timer: timer, timers: timers, moveActions: moveActions)
                            .onGeometryChange(for: CGFloat.self) {
                                $0.size.height
                            } action: {
                                heights[timer.id] = $0
                            }
                    }
                }
                .animation(
                    reduceMotion ? nil : .snappy(duration: 0.3), value: timers.ordered(at: context.date).map(\.id))
            }
            .padding(TimerTrayFit.gap)
            // Lifted, the timers' buttons are off: letting go of the tray over a timer must not
            // open it or add a minute (build 148's QA).
            .disabled(lifted)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                listHeight = $0
            }
        }
        .onScrollGeometryChange(for: [CGFloat].self) { geometry in
            let above = max(geometry.contentOffset.y + geometry.contentInsets.top, 0)
            let below = max(
                geometry.contentSize.height - geometry.containerSize.height - above, 0)
            return [above, below]
        } action: { _, edges in
            hiddenAbove = edges[0]
            hiddenBelow = edges[1]
        }
        // A soft fade at an edge with more timers past it, over the part of the next timer that
        // shows there, so it's clear the list scrolls.
        .mask(
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(hiddenAbove > 1 ? 0 : 1), .black], startPoint: .top, endPoint: .bottom
                )
                .frame(height: fade)
                Color.black
                LinearGradient(
                    colors: [.black, .black.opacity(hiddenBelow > 1 ? 0 : 1)], startPoint: .top, endPoint: .bottom
                )
                .frame(height: fade)
            }
        )
        .scrollIndicators(listHeight > cap ? .visible : .hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(lifted || listHeight <= cap)
        // Whole timers, and when there are more, the top of the next one under the fade.
        .frame(height: listHeight > cap + 1 ? cap + TimerTrayFit.peek(rowHeight: rowHeight) : max(listHeight, 1))
        .fixedSize(horizontal: true, vertical: false)
        .background(
            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .fill(DS.Colors.surface.opacity(lifted ? 0.7 : 0.35))
        )
        // The grab edge: a fine outline that reads as something to pick up, in light and dark
        // (thinner after Merrill's build 148 review).
        .overlay(
            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .strokeBorder(Color.primary.opacity(lifted ? 0.3 : 0.14), lineWidth: lifted ? 1.5 : 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 38, style: .continuous))
        .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: 18, y: 8)
        .scaleEffect(lifted && !reduceMotion ? 1.04 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Timers"))
        // Where the tray is drawn, for the UI tests.
        .qaMarker(Self.id, label: corner.rawValue, isShown: true)
    }

    /// VoiceOver's way to move the tray, offered on each timer.
    private var moveActions: [(String, () -> Void)] {
        corner.others.map { place in (place.moveName, { settle(at: place, haptic: false) }) }
    }

    /// Hold about 0.4 s (a light tap says it's picked up), then drag. Alongside the timers' own
    /// buttons, so a quick tap still reaches the timer under the finger and a quick swipe still
    /// scrolls the list; once it's lifted the buttons are off, so a move never presses one.
    private func move(in area: CGSize) -> some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                switch value {
                case .first(true):
                    break
                case .second(true, let dragValue):
                    if !lifted {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.15)) { lifted = true }
                    }
                    drag = dragValue?.translation ?? .zero
                default:
                    break
                }
            }
            .onEnded { value in
                guard case .second(true, let dragValue) = value else {
                    lifted = false
                    return
                }
                let start = corner.center(tray: traySize, in: area, inset: Self.inset)
                let moved = dragValue?.translation ?? .zero
                let thrown = dragValue?.predictedEndTranslation ?? moved
                let landing = TimerTrayCorner.landing(
                    center: CGPoint(x: start.x + moved.width, y: start.y + moved.height),
                    predicted: CGPoint(x: start.x + thrown.width, y: start.y + thrown.height), in: area)
                settle(at: landing, haptic: true)
            }
    }

    private func settle(at place: TimerTrayCorner, haptic: Bool) {
        if haptic { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.78)) {
            cornerName = place.rawValue
            drag = .zero
            lifted = false
        }
    }
}

extension TimerTrayCorner {
    nonisolated var unitPoint: UnitPoint {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }
}

/// For the UI tests: `QA_COOK_TIMERS=25` opens cooking with that many timers running (issue 5's
/// 0, 1, 3 and 25). Debug builds launched with QA markers only.
nonisolated enum QATimerSeed {
    static let count: Int? = {
        #if DEBUG
            seedCount(environment: ProcessInfo.processInfo.environment)
        #else
            nil
        #endif
    }()

    static func seedCount(environment: [String: String]) -> Int? {
        guard environment["QA_MARKERS"] == "1", let n = environment["QA_COOK_TIMERS"].flatMap(Int.init), n >= 0
        else { return nil }
        return min(n, 60)
    }
}
