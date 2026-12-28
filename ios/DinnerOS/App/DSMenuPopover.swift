import SwiftUI
import UIKit

/// A More menu drawn by the screen itself: an opaque card under its button, with a red row for
/// a destructive item (Hark's review item 8, build 122).
///
/// The system `Menu` is glass on iOS 26, so whatever is under it (a photo, Start Cooking) shows
/// through, and on iPhone Duo's cover screen it spread across the button rail. A `.popover`
/// (build 121) broke instead: it was attached to a toolbar item, and the menu's measured height
/// changed the screen's state while it was up, which rebuilt the toolbar item and left the
/// popover orphaned, so a row's tap couldn't close it or run anything. This is an overlay, not a
/// presentation: nothing for the toolbar to rebuild, a row's action runs at once, and the card is
/// kept inside the screen's safe area.
///
/// Use it in two parts: `DSMenuButton` in the toolbar, which reports where it is, and
/// `.dsMenuPopover(isPresented:anchor:items:)` on the screen's root, which draws the card.
struct DSMenuItem: Identifiable {
    let title: String
    let systemImage: String
    var role: ButtonRole?
    /// Shown dimmed and not tappable, like a system menu's disabled row.
    var isDisabled = false
    /// Starts a new group under a line, with this heading over it ("Autopilot"), or with no
    /// heading when it's empty.
    var group: String?
    /// The choice in effect, shown with a checkmark, like a system menu's selected row.
    var isChecked = false
    /// Tells apart two rows that could share a title in different groups, and keeps a row's id
    /// steady when its title changes ("Skip in Every Recipe" is `skip|every`).
    var identity: String?
    /// Rows this one opens in the card's place, under a row back (Autopilot's, on the Menu's
    /// week menu). On a small iPhone the week menu ran past the bottom of the screen with them
    /// all at its top level (Hark's build 123 review, round 9).
    var submenu: [DSMenuItem] = []
    /// The row back out of a submenu, drawn at its top.
    var isBackRow = false
    let action: () -> Void

    var id: String { identity ?? title }

    var isDestructive: Bool { role == .destructive }

    var opensSubmenu: Bool { !submenu.isEmpty }

    /// A row that opens `items` in the card's place, with a row back to the rest.
    static func submenu(_ title: String, systemImage: String, group: String? = nil, items: [DSMenuItem])
        -> DSMenuItem
    {
        DSMenuItem(
            title: title, systemImage: systemImage, group: group, identity: "submenu|\(title)", submenu: items,
            action: {})
    }
}

/// The rows a menu card shows: its own, or an open submenu's under a row back.
enum DSMenuRows {
    static func shown(_ items: [DSMenuItem], openSubmenu: String?) -> [DSMenuItem] {
        guard let openSubmenu, let parent = items.first(where: { $0.id == openSubmenu && $0.opensSubmenu })
        else { return items }
        var rows = parent.submenu
        // Its own heading is the row back, so its first row starts a group with none.
        rows[0].group = ""
        let back = DSMenuItem(
            title: parent.title, systemImage: "chevron.left", identity: "back|\(parent.title)", isBackRow: true,
            action: {})
        return [back] + rows
    }
}

/// Where the menu's card goes, in the coordinates of the screen it covers.
nonisolated enum DSMenuPlacement {
    /// The card's trailing edge: under the button's trailing edge, but never past the screen's
    /// own edge less a margin. On iPhone Duo's cover screen the button sits in the rail outside
    /// the screen's frame (which still reports the rail as a trailing inset), so the card stops
    /// at the content's edge. With no button measured yet, at the safe area's margin.
    static func trailingEdge(anchor: CGRect, containerWidth: CGFloat, trailingInset: CGFloat) -> CGFloat {
        guard anchor.width > 0 else { return containerWidth - trailingInset - DS.Space.s }
        return min(anchor.maxX, containerWidth - DS.Space.s)
    }

    /// The card's top edge: just under the button, or at the top of the safe area when there's
    /// no button measured yet. Never above the top of the screen's content (0 here): a button in
    /// the navigation bar ends inside the bar, and a row drawn there sat under the bar, which
    /// took its taps, so "Low-Stock Alerts…" and "Edit Recipe" did nothing on a large iPhone
    /// (build 122).
    ///
    /// A button beside the content, in the iPhone Duo's cover-screen rail, has nothing under it
    /// for the card to hang from, so the card starts at the content's top instead: from under
    /// the button it had room for half the Menu's week menu (build 122).
    static func top(anchor: CGRect, topInset: CGFloat, containerWidth: CGFloat = .infinity) -> CGFloat {
        guard anchor.height > 0 else { return topInset + DS.Space.s }
        if anchor.minX >= containerWidth { return DS.Space.s }
        return max(anchor.maxY, 0) + DS.Space.s
    }

    /// The card's widest: the space left of its trailing edge, less the leading margin.
    static func maxWidth(trailingEdge: CGFloat, leadingInset: CGFloat) -> CGFloat {
        max(0, trailingEdge - leadingInset - DS.Space.s)
    }

    /// The card's width: as wide as its widest row (`ideal`), but never past `maxWidth` or the
    /// width it's offered (`proposed`, nil when none). A row's title that's longer wraps instead
    /// of widening the card, so the card can't run off the screen's leading edge.
    static func cardWidth(ideal: CGFloat, proposed: CGFloat?, maxWidth: CGFloat) -> CGFloat {
        min(ideal, maxWidth, proposed ?? .infinity)
    }

    /// The card's tallest: from its top to the bottom of the safe area, less a margin. A longer
    /// menu (the Menu's week menu on the iPhone Duo's cover screen) scrolls inside the card.
    static func maxHeight(top: CGFloat, containerHeight: CGFloat, bottomInset: CGFloat) -> CGFloat {
        max(DS.Size.tapTarget, containerHeight - bottomInset - top - DS.Space.s)
    }

    /// A list row's card's top edge, for a card `cardHeight` tall, so the whole card is on screen
    /// between `roomTop` and `roomBottom`: under the button when it fits there, else above it,
    /// else as low as it fits, over the row. Under a low Shop row a small iPhone had room for
    /// part of Change Product's menu either way, and "Same As Another Item…" was cut off above
    /// the tab bar (Hark's build 123 review, round 8). Only a card taller than the whole room
    /// starts at its top (and scrolls).
    static func flippingTop(anchor: CGRect, cardHeight: CGFloat, roomTop: CGFloat, roomBottom: CGFloat) -> CGFloat {
        let below = max(anchor.maxY, roomTop) + DS.Space.s
        if below + cardHeight <= roomBottom { return below }
        let above = min(anchor.minY - DS.Space.s, roomBottom) - cardHeight
        if above >= roomTop { return above }
        return max(roomTop, roomBottom - cardHeight)
    }
}

extension DS.Size {
    /// A More menu's narrowest: "Delete Recipe" on one line with room to spare.
    static let menuMinWidth: CGFloat = 250
}

/// The toolbar button that opens a `.dsMenuPopover`, with the tab toolbars' More icon. It reports
/// its frame to `anchor`, so the card opens under it.
struct DSMenuButton<Label: View>: View {
    @Binding var isPresented: Bool
    @Binding var anchor: CGRect
    var accessibilityLabel: LocalizedStringKey = "More"
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            label()
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: { frame in
                    if frame != anchor { anchor = frame }
                }
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

extension DSMenuButton where Label == Image {
    init(isPresented: Binding<Bool>, anchor: Binding<CGRect>) {
        self.init(isPresented: isPresented, anchor: anchor) {
            Image(systemName: TabHeader.moreSystemImage)
        }
    }
}

extension View {
    /// The card for a `DSMenuButton`, drawn over this view (put it on the screen's root, after
    /// any pinned bars, so a tap anywhere outside the card closes it).
    /// `flips`: opens above the button when it's low on the screen (a list row's menu).
    func dsMenuPopover(isPresented: Binding<Bool>, anchor: CGRect, items: [DSMenuItem], flips: Bool = false)
        -> some View
    {
        overlay {
            DSMenuLayer(isPresented: isPresented, anchor: anchor, items: items, flips: flips)
        }
    }
}

private struct DSMenuLayer: View {
    @Binding var isPresented: Bool
    let anchor: CGRect
    let items: [DSMenuItem]
    var flips = false
    /// The card's height as drawn, for placing a list row's card wholly on screen.
    @State private var cardHeight: CGFloat = 0

    var body: some View {
        // A list row's menu may cover the screen's pinned bars (Shop's week bar and Open in
        // Walmart bar), as the system menu does: measured inside them, a small iPhone had room
        // for two of Change Product's choices either way (Hark's build 123 review). It still
        // keeps clear of the status bar, the toolbar and the tab bar.
        if flips {
            // The page's own top, under its pinned bars drawn above this layer (Shop's week
            // bar): the card stops there, or its top rows sat under the bar.
            GeometryReader { page in
                layer(pageTop: page.frame(in: .global).minY).ignoresSafeArea()
            }
        } else {
            layer(pageTop: 0)
        }
    }

    /// What a list row's menu keeps clear of, over the whole screen: the status bar and the
    /// toolbar at the top, and the tab bar at the bottom, measured where it's drawn (on iOS 26 a
    /// small iPhone's floating bar starts 83 points up; an iPad's tabs are at the top, and the
    /// iPhone Duo's cover screen has them in its side rail), with a margin so the last row isn't
    /// flush with it (Hark's build 123 review, round 8).
    private func screenInsets(width: CGFloat, height: CGFloat, pageTop: CGFloat) -> EdgeInsets {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
        let safe = window?.safeAreaInsets ?? .zero
        let isWide = width >= 700
        let tabBarTop = window.flatMap { Self.bottomTabBarTop(in: $0) }
        let bottom =
            tabBarTop.map { max(0, (window?.bounds.height ?? height) - $0) }
            ?? (safe.bottom + (isWide ? 0 : 49))
        return EdgeInsets(
            top: max(safe.top + (isWide ? 72 : 44), pageTop) + DS.Space.s, leading: safe.left,
            bottom: bottom + DS.Space.s, trailing: safe.right)
    }

    /// The top of a tab bar shown along the bottom of the window, if there is one.
    private static func bottomTabBarTop(in window: UIWindow) -> CGFloat? {
        var found: CGFloat?
        func visit(_ view: UIView) {
            if let bar = view as? UITabBar, !bar.isHidden, bar.alpha > 0.01, bar.window != nil {
                let frame = bar.convert(bar.bounds, to: window)
                if frame.height > 0, frame.minY > window.bounds.midY {
                    found = min(found ?? frame.minY, frame.minY)
                }
                return
            }
            view.subviews.forEach(visit)
        }
        visit(window)
        return found
    }

    private func layer(pageTop: CGFloat) -> some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let local = anchor.offsetBy(dx: -origin.x, dy: -origin.y)
            let insets =
                flips
                ? screenInsets(width: proxy.size.width, height: proxy.size.height, pageTop: pageTop)
                : proxy.safeAreaInsets
            let trailing = DSMenuPlacement.trailingEdge(
                anchor: local, containerWidth: proxy.size.width, trailingInset: insets.trailing)
            let roomBottom = proxy.size.height - insets.bottom
            let top =
                flips
                ? DSMenuPlacement.flippingTop(
                    anchor: local, cardHeight: cardHeight, roomTop: insets.top, roomBottom: roomBottom)
                : DSMenuPlacement.top(anchor: local, topInset: 0, containerWidth: proxy.size.width)
            ZStack(alignment: .topLeading) {
                if isPresented {
                    // A tap anywhere else closes it, as with the system menu.
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { isPresented = false }
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                    DSMenuCard(
                        items: items,
                        maxWidth: DSMenuPlacement.maxWidth(trailingEdge: trailing, leadingInset: insets.leading),
                        maxHeight: flips
                            ? max(DS.Size.tapTarget, roomBottom - insets.top)
                            : DSMenuPlacement.maxHeight(
                                top: top, containerHeight: proxy.size.height, bottomInset: insets.bottom)
                    ) { isPresented = false }
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: { height in
                        if height != cardHeight { cardHeight = height }
                    }
                    // Placed once it's measured, so it doesn't open in one place and jump.
                    .opacity(flips && cardHeight == 0 ? 0 : 1)
                    .frame(
                        maxWidth: DSMenuPlacement.maxWidth(trailingEdge: trailing, leadingInset: insets.leading),
                        alignment: .trailing
                    )
                    .frame(width: trailing, alignment: .trailing)
                    .offset(y: top)
                    // Gone at once on closing, so the row tapped can't be found again
                    // (or tapped) while whatever it opened comes up.
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.9, anchor: .topTrailing).combined(with: .opacity),
                            removal: .identity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .animation(.snappy(duration: 0.2), value: isPresented)
        // The card is modal to VoiceOver: move its focus into the card on opening, and back to
        // the page on closing.
        .onChange(of: isPresented) {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }
}

/// Sizes the card to its widest row, up to `maxWidth`, and hands the rows that width so a long
/// title wraps. `fixedSize()` on both axes gave the rows their full one-line width, which a
/// frame outside could not narrow (a 60-character meal name ran the card off the left edge).
private struct DSMenuWidthLayout: Layout {
    let maxWidth: CGFloat

    private func width(_ subview: LayoutSubview, _ proposal: ProposedViewSize) -> CGFloat {
        let ideal = subview.sizeThatFits(ProposedViewSize(width: nil, height: nil)).width
        return DSMenuPlacement.cardWidth(ideal: ideal, proposed: proposal.width, maxWidth: maxWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let width = width(subview, proposal)
        let size = subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The card: one row per item on an opaque surface, the destructive one in red.
private struct DSMenuCard: View {
    let items: [DSMenuItem]
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let close: () -> Void
    /// The submenu shown in the card's place, by its row's id.
    @State private var openSubmenu: String?

    private var shown: [DSMenuItem] { DSMenuRows.shown(items, openSubmenu: openSubmenu) }

    var body: some View {
        // As tall as its rows when they fit, and scrolling inside the tallest it may be when
        // they don't: a scroll view alone always took the whole height.
        ViewThatFits(in: .vertical) {
            card(sized(rows))
            card(
                ScrollView {
                    sized(rows)
                }
                .scrollBounceBehavior(.basedOnSize))
        }
        // At the top of the room it's given, not centered in it: the card hugs its rows.
        .frame(maxHeight: maxHeight, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dsMenu.card")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            if openSubmenu != nil { openSubmenu = nil } else { close() }
        }
        // VoiceOver starts again at the top of the rows that took the card's place.
        .onChange(of: openSubmenu) {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    /// What a row does: opens its submenu, goes back out of one, or runs and closes the card.
    private func tap(_ item: DSMenuItem) {
        if item.isBackRow {
            withAnimation(.snappy(duration: 0.2)) { openSubmenu = nil }
        } else if item.opensSubmenu {
            withAnimation(.snappy(duration: 0.2)) { openSubmenu = item.id }
        } else {
            // Closed first, so whatever the row opens (a sheet, a confirmation) has nothing
            // over it.
            close()
            item.action()
        }
    }

    /// The rows at the card's width: their widest, no wider than `maxWidth`, as tall as they
    /// need (a long title wraps).
    private func sized(_ content: some View) -> some View {
        DSMenuWidthLayout(maxWidth: maxWidth) { content }
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The opaque card around the rows, as wide as its widest row.
    private func card(_ content: some View) -> some View {
        content
            .fixedSize(horizontal: true, vertical: false)
            .background(DS.Colors.menuSurface, in: .rect(cornerRadius: DS.Radius.large))
            .clipShape(.rect(cornerRadius: DS.Radius.large))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.large).strokeBorder(DS.Colors.cardStroke)
            }
            .shadow(color: DS.Colors.menuShadow, radius: DS.Space.l, y: DS.Space.xxs)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                if let group = item.group, index > 0 {
                    // A wider gap than a row's line, like a system menu's groups.
                    DS.Colors.menuGroupGap.frame(height: DS.Space.xs)
                    if !group.isEmpty { groupHeading(group) }
                } else if let group = item.group, !group.isEmpty {
                    groupHeading(group)
                } else if index > 0 {
                    Divider()
                }
                Button(role: item.role) {
                    tap(item)
                } label: {
                    DSIconRow(systemImage: item.systemImage, tint: tint(item)) {
                        HStack(spacing: DS.Space.m) {
                            Text(item.title).foregroundStyle(tint(item))
                                .lineLimit(2).truncationMode(.middle)
                                .fontWeight(item.isBackRow ? .semibold : nil)
                            if item.isChecked || item.opensSubmenu {
                                Spacer(minLength: 0)
                                Image(systemName: item.isChecked ? "checkmark" : "chevron.right")
                                    .font(DS.Typography.body.weight(.semibold))
                                    .foregroundStyle(item.isChecked ? DS.Colors.accent : DS.Colors.secondaryText)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .font(DS.Typography.body)
                    .padding(.horizontal, DS.Space.l)
                    .frame(minHeight: DS.Size.tapTarget)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(item.isDisabled)
                .accessibilityAddTraits(item.isChecked ? .isSelected : [])
                .accessibilityLabel(item.isBackRow ? Text("Back") : Text(item.title))
                .accessibilityHint(item.opensSubmenu ? Text("Shows more choices") : Text(""))
                .accessibilityIdentifier(
                    item.isBackRow ? "dsMenu.back" : item.opensSubmenu ? "dsMenu.submenu" : "")
            }
        }
        .frame(minWidth: DS.Size.menuMinWidth, alignment: .leading)
    }

    private func groupHeading(_ title: String) -> some View {
        Text(title)
            .font(DS.Typography.footnote.weight(.semibold))
            .foregroundStyle(DS.Colors.secondaryText)
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.xs)
            .padding(.bottom, DS.Space.xxs)
            .accessibilityAddTraits(.isHeader)
    }

    private func tint(_ item: DSMenuItem) -> Color {
        if item.isDisabled { return DS.Colors.disabledText }
        return item.isDestructive ? DS.Colors.destructive : Color.primary
    }
}

extension DS.Colors {
    /// A menu card's fill: opaque, a step up from the screen in dark mode.
    static let menuSurface = Color(.secondarySystemGroupedBackground)
    /// A menu card's shadow, so it lifts off a photo or a white page.
    static let menuShadow = Color.black.opacity(0.22)
    /// The band between a menu card's groups, a step darker than its rows.
    static let menuGroupGap = Color(.tertiarySystemFill)
}

/// The system share sheet, shown from a menu row: a `ShareLink` can't live in a menu that closes
/// as its row is tapped. On iPad it points at `anchor` (the More button), in window coordinates.
@MainActor
enum DSShareSheet {
    static func present(_ url: URL, subject: String, anchor: CGRect) {
        guard
            let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow),
            var top = window.rootViewController
        else { return }
        while let presented = top.presentedViewController { top = presented }
        let sheet = UIActivityViewController(
            activityItems: [DSShareItem(url: url, subject: subject)], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = window
            popover.sourceRect =
                anchor.isEmpty
                ? CGRect(origin: CGPoint(x: window.bounds.midX, y: window.bounds.midY), size: .zero) : anchor
        }
        top.present(sheet, animated: true)
    }
}

/// A link to share, with the subject Mail uses for it.
private final class DSShareItem: NSObject, UIActivityItemSource {
    let url: URL
    let subject: String

    init(url: URL, subject: String) {
        self.url = url
        self.subject = subject
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }

    func activityViewController(
        _ controller: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? { url }

    func activityViewController(
        _ controller: UIActivityViewController, subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String { subject }
}
