import CoreGraphics
import Testing

@testable import DinnerOS

/// A bottom bar's fade at rest against the page's text: every line reads whole above the fade or
/// lies wholly under its solid part or the bar (Hark's build 123 review, round 12: "Cooking Steps"
/// half faded on an iPad, a description's lines ghosted on a large iPhone, Add Nutrition under
/// the fade on the Duo, Shop's "Walmart opens here…" and "Already in your Walmart cart" captions).
struct DSRestTextTests {
    private func lines(_ count: Int, from top: CGFloat, pitch: CGFloat = 22) -> DSRestText.Block {
        DSRestText.Block(top: top, bottom: top + CGFloat(count) * pitch, pitch: pitch, kind: .lines)
    }

    /// No head lies part way in the ramp (from `fadeTop` to `solidFrom`).
    private func clear(_ heads: [ClosedRange<CGFloat>], fadeTop: CGFloat, solidFrom: CGFloat) -> Bool {
        heads.allSatisfy { $0.upperBound <= fadeTop + 0.5 || $0.lowerBound >= solidFrom - 0.5 }
    }

    @Test func aParagraphIsReadLineByLine() {
        let heads = DSRestText.heads(lines(3, from: 100))
        #expect(heads.count == 3)
        // Each line's letters, inside its 22-point box.
        #expect(abs(heads[0].lowerBound - (100 + 22 * DSRestText.inkTop)) < 0.01)
        #expect(abs(heads[2].upperBound - (166 - 22 * DSRestText.inkBottom)) < 0.01)
        // A row's name: only its first line must read whole.
        let row = DSRestText.Block(top: 100, bottom: 160, pitch: 22, kind: .head)
        #expect(DSRestText.heads(row).count == 1)
        // A button: the whole of it, to its edges.
        let button = DSRestText.Block(top: 100, bottom: 150, pitch: nil, kind: .whole)
        #expect(DSRestText.heads(button) == [100...150])
        // Line counts round to the nearest whole line.
        #expect(DSRestText.lineCount(height: 221, pitch: 22) == 10)
        #expect(DSRestText.lineCount(height: 10, pitch: 22) == 1)
    }

    @Test func aFadeOverNoTextStaysAsItIs() {
        let spared = DSRestText.sparing(fadeTop: 600, solidFrom: 632, blocks: [lines(5, from: 400)])
        #expect(spared.fadeTop == 600)
        #expect(spared.solidFrom == 632)
    }

    /// The large iPhone's description: its lines run on into the fade at rest. The fade starts
    /// under the last line that reads whole, and the line after it is hidden under the solid part.
    @Test func aParagraphRunningIntoTheFadeEndsOnAWholeLine() {
        let paragraph = lines(12, from: 400)
        let barTop: CGFloat = 640
        let spared = DSRestText.sparing(fadeTop: barTop - 32, solidFrom: barTop, blocks: [paragraph])
        let heads = DSRestText.heads(paragraph)
        #expect(clear(heads, fadeTop: spared.fadeTop, solidFrom: spared.solidFrom))
        #expect(spared.solidFrom - spared.fadeTop >= DSRestText.shortestRamp - 0.01)
        // As much of the paragraph shows as can: every line ending above the bar's usual fade
        // still reads.
        #expect(heads.filter { $0.upperBound <= spared.fadeTop + 0.5 }.count >= 9)
    }

    /// The iPad in portrait: "Cooking Steps" straddled the fade's top. The fade starts under it
    /// when there's room for a ramp before the bar, else the heading goes under the solid part.
    @Test func aHeadingAtTheFadesTopReadsWholeOrHides() {
        let barTop: CGFloat = 1000
        let usualTop = barTop - 32
        // Its letters at 960 to 985: room under it for a ramp before the bar.
        let heading = DSRestText.Block(top: 954, bottom: 990, pitch: nil, kind: .whole)
        var spared = DSRestText.sparing(fadeTop: usualTop, solidFrom: barTop, blocks: [heading])
        #expect(clear(DSRestText.heads(heading), fadeTop: spared.fadeTop, solidFrom: spared.solidFrom))
        #expect(spared.solidFrom == barTop)
        // Its letters running down to the bar: hidden, the line above it reading whole.
        let low = DSRestText.Block(top: 970, bottom: 1010, pitch: nil, kind: .whole)
        let above = lines(1, from: 920)
        spared = DSRestText.sparing(fadeTop: usualTop, solidFrom: barTop, blocks: [above, low])
        let heads = DSRestText.heads(above) + DSRestText.heads(low)
        #expect(clear(heads, fadeTop: spared.fadeTop, solidFrom: spared.solidFrom))
        #expect(spared.solidFrom <= DSRestText.heads(low)[0].lowerBound + 0.01)
        #expect(spared.fadeTop >= DSRestText.heads(above)[0].upperBound)
    }

    /// Shop's rows, read whole: the fade sits between two rows, never over one ("Jasmine Rice"
    /// ghosted above the Walmart note on an iPad, the helper line under Start Over on the Duo).
    @Test func listRowsRestBetweenTheFade() {
        // Rows 60, 80 and 60 tall, each read inside its padding, as `DSListRows` gives them.
        let rows = [(400, 460), (460, 540), (540, 600)].map { top, bottom in
            DSRestText.Block(
                top: CGFloat(top) + DSRestText.wholeInset, bottom: CGFloat(bottom) - DSRestText.wholeInset, pitch: nil,
                kind: .whole)
        }
        for barTop in stride(from: CGFloat(470), through: 640, by: 3) {
            let fade = DSRestText.fade(barTop: barTop, usual: 56, blocks: rows)
            let fadeTop = barTop - fade.height
            let solidFrom = barTop - fade.solid
            #expect(clear(rows.flatMap(DSRestText.heads), fadeTop: fadeTop, solidFrom: solidFrom), "bar at \(barTop)")
            #expect(fade.height >= fade.solid + DSRestText.shortestRamp - 0.01)
            #expect(fade.solid >= 0)
        }
    }

    /// A row too tall to hide whole over the bar (a list's section background, a tall card)
    /// leaves the usual fade, never a screen of blank.
    @Test func aTallRowIsNeverHiddenWhole() {
        let tall = DSRestText.Block(top: -100, bottom: 800, pitch: nil, kind: .whole)
        #expect(DSRestText.fade(barTop: 700, usual: 56, blocks: [tall]) == DSRestText.Fade(height: 56, solid: 0))
    }

    /// Where the usual fade cuts nothing it stays the usual fade, with no solid part.
    @Test func theUsualFadeWhenNothingIsCut() {
        let row = DSRestText.Block(top: 300, bottom: 360, pitch: nil, kind: .whole)
        #expect(DSRestText.fade(barTop: 500, usual: 56, blocks: [row]) == DSRestText.Fade(height: 56, solid: 0))
    }

    /// On the recipe page the ingredients' own fade stands, and the other text is kept clear of it.
    @Test func theIngredientFitKeepsClearOfOtherText() {
        let fit = IngredientPeek.Fit.usual(barTop: 700)
        let spared = IngredientPeek.sparing(fit, blocks: [lines(1, from: 660)])
        #expect(spared.barTop == 700)
        #expect(clear(DSRestText.heads(lines(1, from: 660)), fadeTop: spared.fadeTop, solidFrom: spared.solidFrom))
        #expect(IngredientPeek.sparing(fit, blocks: []) == fit)
    }

    /// The marker the UI tests read a block from.
    @Test func theMarkerSaysHowABlockIsRead() {
        #expect(DSRestText.label(kind: .lines, pitch: 22) == "lines 22.0")
        #expect(DSRestText.label(kind: .whole, pitch: 22) == "whole")
        #expect(DSRestText.label(kind: .head, pitch: nil) == "head")
    }

    /// Hark's build 136 review: Shop's list rested cut flat with a 40 to 100 point blank band above
    /// the tab bar, a row read whole and hidden behind the fade's solid part. A row that marks its
    /// name is read by that name alone, so the fade rests under the name and the band is gone.
    @Test func aRowThatMarksItsNameIsReadByIt() {
        let whole = DSRestText.Block(top: 601.5, bottom: 690, pitch: nil, kind: .whole)
        let other = DSRestText.Block(top: 500, bottom: 598.5, pitch: nil, kind: .whole)
        let name = DSRestText.Block(top: 612, bottom: 656, pitch: 22, kind: .head)
        let away = DSRestText.Block(top: 900, bottom: 944, pitch: 22, kind: .head)
        let merged = DSRestText.merging(rows: [other, whole], texts: [name, away])
        // The marked row is read by its name; the other row stays whole; a row scrolled away is
        // left out.
        #expect(merged == [other, name])
        #expect(DSRestText.merging(rows: [other, whole], texts: []) == [other, whole])

        // Read whole, the row straddling the bar at 680 hides behind a 78-point solid band.
        let before = DSRestText.fade(barTop: 680, usual: 24, blocks: [other, whole])
        #expect(before.solid >= 78)
        // Read by its name, the name shows and the fade lies over the rest of the row.
        let after = DSRestText.fade(barTop: 680, usual: 24, blocks: merged)
        #expect(after.solid == 0)
        let heads = merged.flatMap(DSRestText.heads)
        #expect(clear(heads, fadeTop: 680 - after.height, solidFrom: 680 - after.solid))
        // A name cut by the bar itself hides, with no more than its own line blank above the bar.
        let low = DSRestText.Block(top: 668, bottom: 712, pitch: 22, kind: .head)
        let cut = DSRestText.fade(barTop: 680, usual: 24, blocks: [other, low])
        #expect(cut.solid <= 24)
    }

    /// Shop's first run on an SE (build 137's QA): under the Walmart row, the Store Number header
    /// and its field, read whole, left the fade solid over 24 points above the tab bar, a blank
    /// band. Read by their text, the fade rests between the header and the field.
    @Test func shopsFirstRunReadByItsTextLeavesNoBlankBand() {
        let barTop: CGFloat = 584
        let rows = [
            DSRestText.Block(top: 455, bottom: 505, pitch: nil, kind: .whole),  // Walmart
            DSRestText.Block(top: 515, bottom: 553, pitch: nil, kind: .whole),  // Store Number header
            DSRestText.Block(top: 556, bottom: 600, pitch: nil, kind: .whole),  // its field
        ]
        let whole = DSRestText.fade(barTop: barTop, usual: DS.Size.tabBarScrimFade, blocks: rows)
        #expect(whole.solid > 24)
        let texts = [
            DSRestText.Block(top: 466, bottom: 488, pitch: 22, kind: .head),
            lines(1, from: 530),
            lines(1, from: 571),
        ]
        let merged = DSRestText.merging(rows: rows, texts: texts)
        #expect(merged.count == 3)
        let read = DSRestText.fade(barTop: barTop, usual: DS.Size.tabBarScrimFade, blocks: merged)
        #expect(read.solid <= 24)
    }
}
