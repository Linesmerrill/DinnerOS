import Foundation
import Testing

@testable import DinnerOS

/// The end of Put the Groceries Away and what Shop shows after it (Hark's build 123 review,
/// round 12): the finish screen's words and buttons, the banner's count, and "Did You Order
/// These?" clearing once everything in the order is put away.
struct PrepFinishTests {
    private func answer(_ card: PrepCard, _ status: PrepCardStatus) -> PendingPrepAnswer {
        PendingPrepAnswer(
            householdID: "household-1", week: "2026-W38", cardID: card.id, name: card.name, status: status,
            portions: nil)
    }

    private func session(_ cards: String...) throws -> PrepSession {
        try #require(PrepPreviewData.session(cards))
    }

    // MARK: - The finish screen

    @Test func everythingPutAwaySaysItOnceWithNoGoBack() throws {
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.noPhotoJSON)
        let done = start.applying(start.cards.map { answer($0, .done) })
        let text = PrepSummaryText(session: done)
        #expect(text.title == "All Put Away")
        // The line under the title never repeats it ("Everything's put away."): it says where
        // things went (Hark's build 124 review). Saved with no bags, both went in the fridge.
        #expect(text.detail == "2 items in the fridge.")
        #expect(text.detail?.localizedCaseInsensitiveContains("put away") == false)
        #expect(text.goBackTitle == nil)
        // A check, in the app's color: the gray snowflake looked disabled.
        #expect(text.systemImage == "checkmark.circle.fill")
    }

    /// Hark's build 136 review: "9 bags in the freezer" read wrong. The total is the bags each
    /// item was frozen in, a count changed on one item included, never the suggestions.
    @Test func theBagTotalCountsTheBagsChosen() throws {
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.severalBagsJSON)
        let chosen = [2, 1]
        let answers = zip(start.cards, chosen).map { card, bags in
            PendingPrepAnswer(
                householdID: "household-1", week: start.week, cardID: card.id, name: card.name, status: .done,
                portions: bags)
        }
        let done = start.applying(answers)
        #expect(PrepSummaryText(session: done, answers: answers).detail == "3 bags in the freezer.")
        // Two more bags on the second item: two more in the total.
        let more =
            [answers[0]] + [
                PendingPrepAnswer(
                    householdID: "household-1", week: start.week, cardID: start.cards[1].id, name: start.cards[1].name,
                    status: .done, portions: 3)
            ]
        #expect(PrepSummaryText(session: start.applying(more), answers: more).detail == "5 bags in the freezer.")
    }

    @Test func aSkippedItemIsNamedAndOfferedAgain() throws {
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.noPhotoJSON)
        let answers = [answer(start.cards[0], .done), answer(start.cards[1], .skipped)]
        let text = PrepSummaryText(session: start.applying(answers), locale: Locale(identifier: "en_US"))
        #expect(text.title == "Done for Now")
        #expect(text.detail == "You skipped Chicken Thighs.")
        #expect(text.goBackTitle == "Go Back to Chicken Thighs")
        #expect(text.title.lowercased() != text.detail?.lowercased())
    }

    @Test func severalSkippedItemsShareOneButton() throws {
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.noPhotoJSON)
        let text = PrepSummaryText(
            session: start.applying(start.cards.map { answer($0, .skipped) }), locale: Locale(identifier: "en_US"))
        #expect(text.detail == "You skipped Ground Turkey and Chicken Thighs.")
        #expect(text.goBackTitle == "Go Back to the Skipped Ones")
    }

    @Test func nothingToPrepDoesNotRepeatItsTitle() {
        let text = PrepSummaryText(session: nil)
        #expect(text.title == "Nothing to Prep")
        #expect(text.detail == "Every pack was about the size this week needs.")
        #expect(text.goBackTitle == nil)
    }

    // MARK: - The banner's count

    /// Five items and four rows said "8 bags to freeze" for ten (Hark: the count lagged a step).
    @Test func theBannerCountsEveryItemNotOnlyTheRowsShown() throws {
        let start = try session(
            PrepPreviewData.oneBagJSON, PrepPreviewData.severalBagsJSON, PrepPreviewData.noPhotoJSON,
            PrepPreviewData.oneBagJSON, PrepPreviewData.oneBagJSON)
        let banner = PrepBannerPresentation(session: start)
        #expect(banner.rows.count == PrepBannerPresentation.maxRows)
        #expect(banner.countTitle == "10 bags to freeze")
        #expect(banner.moreText == "And 1 more")
    }

    /// An answer on this phone changes the count at once, before the save reaches the server.
    @Test func theBannerCountFollowsAnswersStillSaving() throws {
        let start = try session(PrepPreviewData.severalBagsJSON, PrepPreviewData.noPhotoJSON)
        #expect(PrepBannerPresentation(session: start).countTitle == "7 bags to freeze")
        let after = start.applying([answer(start.cards[0], .done)])
        #expect(PrepBannerPresentation(session: after).detailText == "3 bags to freeze")
    }

    // MARK: - Did You Order These?

    /// Ground Turkey (l1, pending), Cilantro (l2, confirmed), Ground Beef (l3, pending), all in
    /// handoff-1, the handoff the preview cards name.
    private func handoff() throws -> ShoppingHandoff {
        let fields = ShoppingFixtures.proposalFields(
            lines: [
                ShoppingFixtures.lineJSON(
                    id: "l1", key: "ingredient-l1", name: "Ground Turkey", productID: "100000001",
                    displayName: "Test turkey", size: nil, computed: 1,
                    confirmation: ShoppingFixtures.confirmationJSON(status: "pending")),
                ShoppingFixtures.lineJSON(
                    id: "l2", key: "i-cilantro", name: "Cilantro", productID: "100000002", displayName: "Test cilantro",
                    size: nil, computed: 1,
                    confirmation: ShoppingFixtures.confirmationJSON(status: "confirmed", packages: 1)),
                ShoppingFixtures.lineJSON(
                    id: "l3", key: "ingredient-l3", name: "Ground Beef", productID: "100000003",
                    displayName: "Test beef", size: nil, computed: 1,
                    confirmation: ShoppingFixtures.confirmationJSON(status: "pending")),
            ],
            excluded: [], links: [])
        let json = ShoppingFixtures.handoffJSON(id: "handoff-1", status: "open", fields: fields)
        return try JSONCoding.makeDecoder().decode(ShoppingHandoff.self, from: Data(json.utf8))
    }

    @Test func theOrderQuestionAsksAboutEveryUnconfirmedLineBeforePutAway() throws {
        let handoff = try handoff()
        #expect(handoff.linesToReview(after: nil).map(\.id) == ["l1", "l3"])
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.leftoverOnlyJSON)
        #expect(handoff.linesToReview(after: start).map(\.id) == ["l1", "l3"])
    }

    @Test func putAwayLinesAreNotAskedAboutAgain() throws {
        let handoff = try handoff()
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.leftoverOnlyJSON)
        let one = start.applying([answer(start.cards[0], .done)])
        #expect(handoff.linesToReview(after: one).map(\.id) == ["l3"])
        // The last one put away, still only on this phone: nothing is left to ask about.
        let both = start.applying(start.cards.map { answer($0, .done) })
        #expect(handoff.linesToReview(after: both).isEmpty)
    }

    @Test func aSkippedItemIsStillAskedAbout() throws {
        let handoff = try handoff()
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.leftoverOnlyJSON)
        let answered = start.applying([answer(start.cards[0], .done), answer(start.cards[1], .skipped)])
        #expect(handoff.linesToReview(after: answered).map(\.id) == ["l3"])
    }

    @Test func anotherOrdersChecklistDoesNotClearThisOne() throws {
        let handoff = try handoff()
        let other = PrepPreviewData.oneBagJSON.replacingOccurrences(of: "handoff-1", with: "handoff-2")
        let start = try session(other)
        let done = start.applying([answer(start.cards[0], .done)])
        #expect(handoff.linesToReview(after: done).map(\.id) == ["l1", "l3"])
    }

    // MARK: - The order review after a partial put-away

    /// Ground Turkey (l1) put away: the review lists only Ground Beef (l3), and "ordered
    /// everything" names it rather than sending `all`, which would add the turkey again.
    @Test func theReviewLeavesOutWhatWasPutAway() throws {
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.leftoverOnlyJSON)
        let prep = start.applying([answer(start.cards[0], .done), answer(start.cards[1], .skipped)])
        let draft = OrderConfirmationDraft(handoff: try handoff(), prep: prep)
        #expect(draft.lines.map(\.id) == ["l3"])
        #expect(draft.leavesOutPutAway)
        #expect(draft.confirmTitle == "I Ordered It")
        #expect(
            draft.confirmRequest
                == .lines([ConfirmedOrderLine(lineID: "l3", packages: nil, priceCents: nil)], skipRest: true))
    }

    @Test func withNothingPutAwayTheReviewIsUnchanged() throws {
        let draft = OrderConfirmationDraft(handoff: try handoff(), prep: nil)
        #expect(draft.lines.map(\.id) == ["l1", "l3"])
        #expect(!draft.leavesOutPutAway)
        #expect(draft.confirmRequest == .all)
    }

    /// Everything put away: nothing to ask, so the review never opens (the store's
    /// `handoffToReview` is nil and the prompt isn't set).
    @Test func everythingPutAwayLeavesNothingToReview() throws {
        let start = try session(PrepPreviewData.oneBagJSON, PrepPreviewData.leftoverOnlyJSON)
        let prep = start.applying(start.cards.map { answer($0, .done) })
        #expect(OrderConfirmationDraft(handoff: try handoff(), prep: prep).lines.isEmpty)
        #expect(try handoff().linesToReview(after: prep).isEmpty)
    }

    /// A put-away answer still saving: the API doesn't know yet, so "skip the rest" would mark
    /// that item not ordered. It's left off until the save lands.
    @Test func skipTheRestWaitsForPutAwaySaves() {
        let line = ConfirmedOrderLine(lineID: "l3", packages: nil, priceCents: nil)
        let request = ConfirmShoppingOrderRequest.lines([line], skipRest: true)
        let saving = PendingPrepAnswer(
            householdID: "household-1", week: "2026-W38", cardID: "handoff-1:l1", name: "Ground Turkey",
            status: .done, portions: nil)
        #expect(
            ShoppingStore.sparingPutAwayStillSaving(request, handoffID: "handoff-1", pending: [saving])
                == .lines([line], skipRest: false))
        // Nothing saving for this order, or only a skip: unchanged.
        #expect(ShoppingStore.sparingPutAwayStillSaving(request, handoffID: "handoff-1", pending: []) == request)
        #expect(ShoppingStore.sparingPutAwayStillSaving(request, handoffID: "handoff-2", pending: [saving]) == request)
        let skip = PendingPrepAnswer(
            householdID: "household-1", week: "2026-W38", cardID: "handoff-1:l1", name: "Ground Turkey",
            status: .skipped, portions: nil)
        #expect(ShoppingStore.sparingPutAwayStillSaving(request, handoffID: "handoff-1", pending: [skip]) == request)
    }

    // MARK: - Resting against the bar

    /// An iPhone SE: the name, the week's amount and the bags fit; the bag label would rest
    /// across the bar, so it starts just below it.
    @Test func aBlockTheBarWouldCutStartsBelowIt() throws {
        let blocks: [(top: CGFloat, height: CGFloat)] = [(12, 70), (94, 107), (213, 180), (405, 106), (523, 40)]
        let fold = try #require(PrepFold.push(blocks: blocks, visible: 409))
        #expect(fold.index == 3)
        #expect(fold.amount == 409 - 405 + PrepFold.gap)
    }

    @Test func blocksThatFitOrStartBelowTheBarStay() {
        let blocks: [(top: CGFloat, height: CGFloat)] = [(12, 70), (94, 107), (213, 180), (405, 106)]
        #expect(PrepFold.push(blocks: blocks, visible: 600) == nil)
        #expect(PrepFold.push(blocks: blocks, visible: 400) == nil)
    }

    /// Large text: a block that starts in the top half stays, or the screen would be mostly empty.
    @Test func aBlockStartingHighStays() {
        let blocks: [(top: CGFloat, height: CGFloat)] = [(12, 70), (94, 900)]
        #expect(PrepFold.push(blocks: blocks, visible: 600) == nil)
        #expect(PrepFold.push(blocks: [(12, 900)], visible: 600) == nil)
        #expect(PrepFold.push(blocks: [], visible: 0) == nil)
    }
}
