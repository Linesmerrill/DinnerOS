import SwiftUI
import UIKit

// MARK: Text at rest against a bottom fade

/// Where a bottom bar's fade may lie over a page's text at rest: a line of text is either wholly
/// above the fade's top, reading at full strength, or wholly under its solid part or the bar,
/// never half under the fade (Hark's build 123 review, round 12: "Cooking Steps" half faded on an
/// iPad, a description's lines and Shop's captions ghosted above the bar).
///
/// The text comes as blocks (`Block`) in one space down the screen. What must read whole is a
/// block's heads (`heads`): each line of a paragraph, the first line of a row (its name, the rest
/// of the row going on under the fade, as on the recipe page's ingredients), or a whole button
/// or list row. `sparing` moves the fade's ramp into a gap between heads.
nonisolated enum DSRestText {
    /// How a block's text is read.
    enum Kind: String, Equatable, Sendable {
        /// Lines of one font, each a head (a paragraph, a heading).
        case lines
        /// Its first line is the head (a row's name); what's under it may go on in the fade.
        case head
        /// One piece drawn to its edges, read whole or not at all (a button, a heading row).
        case whole
    }

    /// A block of text in one space down the screen: its top and bottom, how far apart its lines
    /// are (`pitch`, one line's height in its font; `nil` for `whole`) and how it's read.
    struct Block: Equatable, Sendable {
        var top: CGFloat
        var bottom: CGFloat
        var pitch: CGFloat?
        var kind: Kind

        func moved(by distance: CGFloat) -> Block {
            Block(top: top + distance, bottom: bottom + distance, pitch: pitch, kind: kind)
        }
    }

    /// The share of a line's height above its letters' tops and below their bottoms: a line's
    /// box runs from above its tallest letters to below its descenders, and a fade over that
    /// room alone veils nothing. Small at the top: with more, the tops of a hidden line's tall
    /// letters showed as a sliver over the solid part (a description on a large iPhone).
    static let inkTop: CGFloat = 0.05
    static let inkBottom: CGFloat = 0.15
    /// How far in from a list row's edges a fade may reach: half the shortest ramp, so the ramp
    /// can sit right on the line between two rows, over neither row's text (`DSListRows`).
    static let wholeInset: CGFloat = 1.5

    /// How many lines a block of `height` holds at `pitch` apart.
    static func lineCount(height: CGFloat, pitch: CGFloat) -> Int {
        guard pitch > 0.5 else { return 1 }
        return max(1, Int((height / pitch).rounded()))
    }

    /// The parts of `block` that must read whole, top to bottom: where their letters are.
    static func heads(_ block: Block) -> [ClosedRange<CGFloat>] {
        let height = block.bottom - block.top
        guard height > 0.5 else { return [] }
        switch block.kind {
        case .whole:
            // A button's capsule shows to its edges: a sliver of one over a fade's solid part
            // read as a cut button (Add Nutrition on the Duo).
            return [block.top...block.bottom]
        case .lines, .head:
            guard let pitch = block.pitch, pitch > 0.5 else { return [block.top...block.bottom] }
            let count = lineCount(height: height, pitch: pitch)
            let line = height / CGFloat(count)
            let shown = block.kind == .head ? 1 : count
            return (0..<shown).map { index in
                let top = block.top + CGFloat(index) * line
                return (top + line * inkTop)...(top + line - line * inkBottom)
            }
        }
    }

    /// The shortest ramp a fade keeps, so what passes into the bar still fades rather than being
    /// cut by a hard line.
    static let shortestRamp: CGFloat = 3
    /// How far under the last line above it a fade starts (a line's letters already end above
    /// its box's bottom, `inkBottom`).
    static let clear: CGFloat = 0

    /// The fade (from `fadeTop` to where it turns solid, `solidFrom`) moved so no head lies part
    /// way in it: unchanged when none does; else its ramp moves into the gap between heads that
    /// keeps the most of the page showing (the lowest `solidFrom`, then the nearest `fadeTop`),
    /// the heads under it hidden by the solid part. `solidFrom` never moves down.
    /// A gap whose solid part would start above `highestSolid` isn't taken.
    static func sparing(
        fadeTop: CGFloat, solidFrom: CGFloat, heads: [ClosedRange<CGFloat>], highestSolid: CGFloat = -.infinity
    ) -> (fadeTop: CGFloat, solidFrom: CGFloat) {
        let cut = heads.contains { $0.upperBound > fadeTop + 0.5 && $0.lowerBound < solidFrom - 0.5 }
        guard cut else { return (fadeTop, solidFrom) }
        // The heads merged where they touch, top to bottom, and the gaps between them.
        var spans: [ClosedRange<CGFloat>] = []
        for head in heads.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = spans.last, head.lowerBound <= last.upperBound {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, head.upperBound)
            } else {
                spans.append(head)
            }
        }
        var gaps: [(above: CGFloat?, below: CGFloat)] = []
        var above: CGFloat? = nil
        for span in spans {
            gaps.append((above, span.lowerBound))
            above = span.upperBound
        }
        gaps.append((above, .infinity))
        var best: (fadeTop: CGFloat, solidFrom: CGFloat)?
        for gap in gaps {
            let solid = min(solidFrom, gap.below)
            guard solid >= highestSolid else { continue }
            let lowest = gap.above.map { $0 + clear } ?? -.infinity
            let top = min(max(fadeTop, lowest), solid - shortestRamp)
            guard top >= lowest - 0.01, solid - top >= shortestRamp - 0.01 else { continue }
            if let current = best {
                let better =
                    solid > current.solidFrom + 0.01
                    || (abs(solid - current.solidFrom) <= 0.01
                        && abs(top - fadeTop) < abs(current.fadeTop - fadeTop))
                if !better { continue }
            }
            best = (top, solid)
        }
        return best ?? (fadeTop, solidFrom)
    }

    /// `sparing` for `blocks`.
    static func sparing(fadeTop: CGFloat, solidFrom: CGFloat, blocks: [Block], highestSolid: CGFloat = -.infinity)
        -> (fadeTop: CGFloat, solidFrom: CGFloat)
    {
        sparing(fadeTop: fadeTop, solidFrom: solidFrom, heads: blocks.flatMap(heads), highestSolid: highestSolid)
    }

    /// The marker label the UI tests read a block's kind and pitch from ("lines 22.0").
    static func label(kind: Kind, pitch: CGFloat?) -> String {
        guard let pitch, kind != .whole else { return kind.rawValue }
        return "\(kind.rawValue) \(String(format: "%.1f", Double(pitch)))"
    }

    /// The identifier of a block's marker for the UI tests.
    static let markerID = "rest.text"
}

/// The text blocks on a page, by the views that report them (`dsRestText`), in the coordinate
/// space `space`. Observable, so a page's fade follows when its layout changes; blocks in a space
/// that doesn't move with the scroll (the page's content) change only then.
@MainActor @Observable final class DSRestTextFrames {
    /// `nil` reports in window coordinates (`.global`), as a list's rows are read (`DSListRows`).
    let space: String?
    private(set) var blocks: [UUID: DSRestText.Block] = [:]

    init(space: String?) {
        self.space = space
    }

    func set(_ id: UUID, _ block: DSRestText.Block?) {
        if blocks[id] != block { blocks[id] = block }
    }

    /// The blocks as they sit with the content scrolled `scrolled` points up.
    func blocks(scrolled: CGFloat) -> [DSRestText.Block] {
        blocks.values.map { $0.moved(by: -scrolled) }
    }
}

extension EnvironmentValues {
    /// Where `dsRestText` blocks report themselves. `nil` reports nothing (but the UI tests'
    /// marker).
    @Entry var dsRestTextFrames: DSRestTextFrames? = nil
}

private struct DSRestTextModifier: ViewModifier {
    let kind: DSRestText.Kind
    let font: Font?
    let marked: Bool
    @Environment(\.dsRestTextFrames) private var frames
    @State private var id = UUID()
    @State private var pitch: CGFloat?
    @State private var top: CGFloat?
    @State private var bottom: CGFloat?

    private func report() {
        guard let frames else { return }
        guard let top, let bottom, bottom - top > 0.5 else {
            frames.set(id, nil)
            return
        }
        if kind != .whole, pitch == nil { return }
        frames.set(id, DSRestText.Block(top: top, bottom: bottom, pitch: kind == .whole ? nil : pitch, kind: kind))
    }

    func body(content: Content) -> some View {
        content
            .background {
                // One line of the block's font, unseen: how far apart its lines are.
                if let font, kind != .whole {
                    Text(verbatim: "Ag")
                        .font(font)
                        .lineLimit(1)
                        .fixedSize()
                        .hidden()
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            if pitch != height {
                                pitch = height
                                report()
                            }
                        }
                }
            }
            // Its top and bottom watched apart, as plain numbers: watched as one frame, a block
            // under the shared recipe's photo kept a place 29 points off after the page laid out.
            .onGeometryChange(for: CGFloat.self) { [space = frames?.space] proxy in
                (space.map { proxy.frame(in: .named($0)) } ?? proxy.frame(in: .global)).minY
            } action: { newTop in
                top = newTop
                report()
            }
            .onGeometryChange(for: CGFloat.self) { [space = frames?.space] proxy in
                (space.map { proxy.frame(in: .named($0)) } ?? proxy.frame(in: .global)).maxY
            } action: { newBottom in
                bottom = newBottom
                report()
            }
            .onDisappear { frames?.set(id, nil) }
            .qaMarker(
                DSRestText.markerID, label: DSRestText.label(kind: kind, pitch: pitch), isShown: marked, behind: true)
    }
}

extension View {
    /// Reports this text (`kind`, set in `font`) to the page's bottom fade (`DSRestText`), so at
    /// rest the fade never lies part way over one of its lines.
    ///
    /// `inCombinedElement`: the text sits inside a row read as one element
    /// (`accessibilityElement(children: .combine)`). It reports to the fade but shows no marker to
    /// the UI tests, whose label would join the row's own: Shop's "Salsa, ..." row read "head 22.0,
    /// Salsa, ...", and the test that finds it by its name lost it (build 137).
    func dsRestText(_ kind: DSRestText.Kind = .lines, font: Font? = nil, inCombinedElement: Bool = false)
        -> some View
    {
        modifier(DSRestTextModifier(kind: kind, font: font, marked: !inCombinedElement))
    }
}

// MARK: List rows at rest

/// A `List`'s rows, headers and footers on the screen, read from the list itself: each is read
/// whole at rest (`DSRestText.Kind.whole`), so a bottom fade over a list sits between them
/// (`DSRestText.sparing`) without every row reporting itself.
@MainActor final class DSListRows {
    fileprivate weak var probe: UIView?

    /// Where the probe's view sits in its window: its bottom, at the fade's own bottom edge.
    var probeBottom: CGFloat? {
        guard let probe, let window = probe.window else { return nil }
        return probe.convert(probe.bounds, to: window).maxY
    }

    /// When a list's fade is set after it comes to rest, in milliseconds: at once, and again as
    /// a list that just opened finishes laying out.
    nonisolated static let settleDelays: [Int] = [0, 300, 900]

    /// How far past a header's or footer's frame its text may run.
    static let supplementaryOverhang: CGFloat = 4

    /// The list's rows, headers and footers that show on the screen, in window coordinates.
    func blocks() -> [DSRestText.Block] {
        guard let probe, let window = probe.window, let list = Self.list(containing: probe) else { return [] }
        // The views on screen as they're drawn: the layout's own numbers for a header or footer
        // that sized itself were its estimate (Shop's "Choose a Walmart product once…" footer
        // drawn where the layout had a gap).
        var views: [(view: UIView, isRow: Bool)] = list.visibleCells.map { ($0, true) }
        for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
            views += list.visibleSupplementaryViews(ofKind: kind).map { ($0, false) }
        }
        return views.compactMap { item in
            guard !item.view.isHidden, item.view.alpha > 0.01, item.view.bounds.height > 1 else { return nil }
            var frame = item.view.convert(item.view.bounds, to: window)
            // A row's text sits inside its padding; a header's or footer's runs to its edges,
            // and can run a little past them.
            frame = frame.insetBy(dx: 0, dy: item.isRow ? DSRestText.wholeInset : -Self.supplementaryOverhang)
            return DSRestText.Block(top: frame.minY, bottom: frame.maxY, pitch: nil, kind: .whole)
        }
    }

    /// The list showing above `view` (the probe, in the bar over the list's bottom): the first
    /// one on screen, from the nearest of the probe's ancestors that holds one, whose frame takes
    /// in the probe's place.
    private static func list(containing view: UIView) -> UICollectionView? {
        guard let window = view.window else { return nil }
        // Just above the bar: the list runs there whether or not it also runs under the bar.
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.minY - 1), to: window)
        // The list showing there: another tab's list stays in the window, laid out under this one.
        var hit = window.hitTest(point, with: nil)
        while let candidate = hit {
            // Not a sideways row of cards inside the list: the list itself.
            if let list = candidate as? UICollectionView, list.bounds.height > window.bounds.height * 0.4 {
                return list
            }
            hit = candidate.superview
        }
        func find(in root: UIView) -> UICollectionView? {
            for child in root.subviews where !child.isHidden && child.alpha > 0.01 {
                if let list = child as? UICollectionView, list.convert(list.bounds, to: window).contains(point) {
                    return list
                }
                if let list = find(in: child) { return list }
            }
            return nil
        }
        var current = view.superview
        while let candidate = current {
            if let list = find(in: candidate) { return list }
            current = candidate.superview
        }
        return nil
    }
}

/// An empty view in the bar over a list's bottom that lets `DSListRows` find the list.
struct DSListRowsProbe: UIViewRepresentable {
    let rows: DSListRows

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        rows.probe = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        rows.probe = view
    }
}

nonisolated extension DSRestText {
    /// A bottom bar's fade: how tall it is, and how much of it, nearest the bar, is solid.
    struct Fade: Equatable, Sendable {
        var height: CGFloat
        var solid: CGFloat = 0
    }

    /// The fade over a bar starting at `barTop`, `usual` tall where that cuts no line, else
    /// moved between lines (`sparing`), for `blocks` at rest (all in one space down the screen).
    /// A row taller than `maxSolid` straddling the bar isn't hidden whole: that would blank most
    /// of the screen, so the fade rests in the best gap below that, or stays as usual.
    static func fade(barTop: CGFloat, usual: CGFloat, blocks: [Block], maxSolid: CGFloat = maxSolid) -> Fade {
        let spared = sparing(
            fadeTop: barTop - usual, solidFrom: barTop, blocks: blocks, highestSolid: barTop - maxSolid)
        let fade = Fade(height: max(barTop - spared.fadeTop, 0), solid: max(barTop - spared.solidFrom, 0))
        return fade.solid > maxSolid ? Fade(height: usual) : fade
    }

    /// The most of a list's fade that's solid: two rows' fade, about a tall row.
    static let maxSolid: CGFloat = 2 * DS.Size.rowEdgeFade

    /// A list's rows (`rows`, each read whole) with the text its rows report (`texts`,
    /// `dsRestText`) in their place: a row holding reported text is read by that text alone, so
    /// the fade can rest under its name, over its amount and notes, instead of hiding the whole
    /// row behind a solid band (Hark's build 136 review: Shop's list cut flat 40 to 100 points
    /// above the tab bar). Rows that report nothing stay whole; text outside every row (a row
    /// scrolled away) is left out.
    static func merging(rows: [Block], texts: [Block]) -> [Block] {
        var merged: [Block] = []
        for row in rows {
            let inside = texts.filter { text in
                let middle = (text.top + text.bottom) / 2
                return middle >= row.top - wholeInset && middle <= row.bottom + wholeInset
            }
            merged += inside.isEmpty ? [row] : inside
        }
        return merged
    }
}

// MARK: The tab bar's scrim over a list at rest

/// `TabBarScrim` over a `List` or `Form`, its fade set for where the list rests: between rows,
/// never over one (`DSRestText.fade`; Hark's build 123 review, round 12: Shop's "Find Your Store
/// Number" and "Send List" half in it). `showsFade` off leaves only the scrim under the bar, for a
/// list with a bar of its own over the tab bar.
private struct DSRestingTabBarEdge: ViewModifier {
    let color: Color
    let showsFade: Bool
    /// Reads the text the rows report (`dsRestText`) in place of their whole rows
    /// (`DSRestText.merging`).
    var readsRowText = false
    @State private var rows = DSListRows()
    @State private var rowTexts = DSRestTextFrames(space: nil)
    @State private var edge: CGFloat?
    @State private var fade = DSRestText.Fade(height: DS.Size.tabBarScrimFade)
    /// How the fade was last set, for the UI tests' log.
    @State private var note = ""

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.dsRestTextFrames) { frames in
                if readsRowText { frames = rowTexts }
            }
            .overlay(alignment: .topLeading) {
                Color.clear.frame(width: 1, height: 1)
                    .qaMarker("qa.tabBarFade", label: note, isShown: showsFade)
                    .allowsHitTesting(false)
            }
            .modifier(
                TabBarScrim(
                    color: color, fadeHeight: showsFade ? fade.height : 0, solid: showsFade ? fade.solid : 0)
            )
            .overlay(alignment: .bottom) {
                DSListRowsProbe(rows: rows)
                    .frame(height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .global).maxY - proxy.safeAreaInsets.bottom
            } action: { bottom in
                edge = bottom
                settle()
            }
            .onScrollPhaseChange { _, phase in
                if phase == .idle { settle() }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height
            } action: { _, _ in
                settle()
            }
    }

    /// The fade for the list as it rests now, once it has laid out: again a moment later, for a
    /// list still laying out its rows as the screen opens (nothing scrolls then to ask again).
    private func settle() {
        Task { @MainActor in
            for delay in DSListRows.settleDelays {
                try? await Task.sleep(for: .milliseconds(delay))
                // Where the fade really ends: read from the probe at its edge (the safe area's
                // bottom put it 34 points off on the Duo's cover screen).
                guard let edge = rows.probeBottom ?? edge else { return }
                let blocks = DSRestText.merging(
                    rows: rows.blocks(), texts: readsRowText ? rowTexts.blocks(scrolled: 0) : [])
                let resting = DSRestText.fade(barTop: edge, usual: DS.Size.tabBarScrimFade, blocks: blocks)
                if QAMarkers.isOn {
                    note = "edge \(Int(edge)) rows \(blocks.count) fade \(Int(resting.height))/\(Int(resting.solid))"
                }
                if resting != fade { withAnimation(.snappy) { fade = resting } }
            }
        }
    }
}

extension View {
    /// The tab bar's scrim (`tabBarEdge`) on a `List` or `Form`, its fade kept off the rows where
    /// the list rests (`DSRestingTabBarEdge`).
    /// With `readsRowText`, rows that mark their name (`dsRestText(.head)`) are read by it, not
    /// whole.
    func dsRestingTabBarEdge(
        _ color: Color = DS.Colors.barBackground, showsFade: Bool = true, readsRowText: Bool = false
    ) -> some View {
        modifier(DSRestingTabBarEdge(color: color, showsFade: showsFade, readsRowText: readsRowText))
    }
}

// MARK: The navigation bar's real bottom

/// Where the navigation bar stops covering the page, read from the bar itself: its frame and
/// anything it draws below it. On an iPad the tabs take the bar's row and the page's title drops
/// to a row under the bar's frame, outside the safe area, and a shared recipe's Ingredients
/// heading rested half under it (Hark's build 123 review, round 12, item 8).
@MainActor enum DSTopBar {
    /// In window coordinates; `nil` with no bar showing near the top.
    static func bottom(in window: UIWindow) -> CGFloat? {
        var bottoms: [CGFloat] = []
        func visible(_ view: UIView) -> Bool { !view.isHidden && view.alpha > 0.01 }
        func search(_ view: UIView) {
            for child in view.subviews where visible(child) {
                if let bar = child as? UINavigationBar {
                    let frame = bar.convert(bar.bounds, to: window)
                    guard frame.height > 1, frame.minY < window.bounds.height / 3 else { continue }
                    var bottom = frame.maxY
                    func drawn(_ view: UIView) {
                        for part in view.subviews where visible(part) && !part.bounds.isEmpty {
                            let partFrame = part.convert(part.bounds, to: window)
                            // What it draws just under its frame (a title row), not a search
                            // field or menu laid out further down.
                            if partFrame.maxY < frame.maxY + maxDrop { bottom = max(bottom, partFrame.maxY) }
                            drawn(part)
                        }
                    }
                    drawn(bar)
                    bottoms.append(bottom)
                } else {
                    search(child)
                }
            }
        }
        search(window)
        return bottoms.max()
    }

    /// How far under its frame a bar's own drawing is taken in: a title row and its room.
    static let maxDrop: CGFloat = 80
}

/// Holds an empty view in the page, so the page can find its window (`DSTopBar`).
@MainActor final class DSWindowProbe {
    fileprivate weak var view: UIView?

    var window: UIWindow? { view?.window }
}

struct DSWindowProbeView: UIViewRepresentable {
    let probe: DSWindowProbe

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        probe.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        probe.view = view
    }
}
