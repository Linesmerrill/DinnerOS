import Foundation

/// A change the member just made on Shop that the list shows at once, before the server has
/// answered and the week's list has been matched again. It stays until a match read after the
/// change was saved comes back, so a pull to refresh can never put the line back.
nonisolated struct ShoppingHold: Equatable, Sendable, Identifiable {
    let id: UUID
    /// The ingredients it covers.
    let ingredientKeys: Set<String>
    /// The one meal it covers, or `nil` for every meal.
    let recipeID: String?
    let scope: GrocerySkipScope
    /// What the row says: "Already have", or "Left out".
    let text: String
    /// The match generation at which the server stored it; `nil` while it's still being sent.
    var savedAt: Int?

    init(
        id: UUID = UUID(), ingredientKeys: Set<String>, recipeID: String?, scope: GrocerySkipScope, text: String,
        savedAt: Int? = nil
    ) {
        self.id = id
        self.ingredientKeys = ingredientKeys
        self.recipeID = recipeID
        self.scope = scope
        self.text = text
        self.savedAt = savedAt
    }

    /// The hold for a skip about to be sent.
    init(_ request: GrocerySkipRequest, keys: Set<String>? = nil) {
        self.init(
            ingredientKeys: keys ?? [request.ingredientKey], recipeID: request.recipeID, scope: request.scope,
            text: request.reason == "have" ? String(localized: "Already have") : String(localized: "Left out"))
    }

    /// The part of a line's shares this hold covers: all of them when it covers every meal, else
    /// the one meal's. `nil` when it doesn't touch the line.
    fileprivate func covered(key: String, shares: [GroceryShare]) -> [GroceryShare]? {
        guard ingredientKeys.contains(ShoppingLineKey.ingredient(of: key)) else { return nil }
        guard let recipeID else { return shares }
        let mine = shares.filter { $0.recipeID == recipeID }
        return mine.isEmpty ? nil : mine
    }
}

extension ShoppingProposal {
    /// The match with `holds` applied: what they cover moves to what the household left out. A
    /// line other meals share keeps those meals' parts, as the server's own match splits it.
    func applying(_ holds: [ShoppingHold]) -> ShoppingProposal {
        guard !holds.isEmpty else { return self }
        var kept: [ShoppingHandoffLine] = []
        var moved: [ShoppingExcludedLine] = []
        for var line in lines {
            var remaining = line.shares
            var touched = false
            for hold in holds {
                guard let part = hold.covered(key: line.ingredientKey, shares: remaining) else { continue }
                touched = true
                var held = line
                held.shareRefs = part
                moved.append(ShoppingExcludedLine(held, holding: hold))
                remaining.removeAll { share in part.contains(share) }
                if remaining.isEmpty { break }
            }
            if !touched {
                kept.append(line)
            } else if !remaining.isEmpty {
                line.shareRefs = remaining
                kept.append(line)
            }
        }
        var rest: [ShoppingExcludedLine] = []
        for line in excluded {
            let isOpen = line.reason == .noProduct || line.reason.needsDecision
            guard isOpen else {
                rest.append(line)
                continue
            }
            var remaining = line.shares
            var touched = false
            for hold in holds {
                guard let part = hold.covered(key: line.ingredientKey, shares: remaining) else { continue }
                touched = true
                var held = line
                held.shareRefs = part
                moved.append(held.leftOut(by: hold))
                remaining.removeAll { share in part.contains(share) }
                if remaining.isEmpty { break }
            }
            if !touched {
                rest.append(line)
            } else if !remaining.isEmpty {
                var other = line
                other.shareRefs = remaining
                rest.append(other)
            }
        }
        return ShoppingProposal(
            provider: provider, week: week, storeID: storeID, lines: kept, excluded: rest + moved,
            cartLinks: cartLinks, affiliateTracked: affiliateTracked, affiliateDisclosure: affiliateDisclosure,
            cart: cart, mealRefs: mealRefs)
    }
}

extension ShoppingExcludedLine {
    fileprivate init(_ line: ShoppingHandoffLine, holding hold: ShoppingHold) {
        self.init(
            ingredientKey: line.ingredientKey, ingredientID: line.ingredientID, name: line.name,
            category: line.category, amounts: line.amounts, quantityText: line.quantityText,
            unquantified: line.unquantified, groceryStatus: line.groceryStatus, reason: .skipped,
            text: hold.text, searchTerms: line.searchTerms, recipeRefs: line.recipeRefs,
            shareRefs: line.shareRefs, skipScope: hold.scope, product: line.product, check: line.check,
            addedRef: line.addedRef, alsoCalledRefs: line.alsoCalledRefs, productChoices: line.productChoices)
    }

    fileprivate func leftOut(by hold: ShoppingHold) -> ShoppingExcludedLine {
        return ShoppingExcludedLine(
            ingredientKey: ingredientKey, ingredientID: ingredientID, name: name, category: category,
            amounts: amounts, quantityText: quantityText, unquantified: unquantified,
            groceryStatus: groceryStatus, reason: .skipped, text: hold.text, searchTerms: searchTerms,
            recipeRefs: self.recipeRefs, shareRefs: self.shareRefs, skipScope: hold.scope,
            product: self.product, check: self.check, addedRef: self.addedRef,
            alsoCalledRefs: self.alsoCalledRefs, productChoices: self.productChoices)
    }
}
