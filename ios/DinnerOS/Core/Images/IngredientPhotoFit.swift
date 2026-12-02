import SwiftUI

/// How an ingredient thumbnail frames its photo, as the API says in the photo URL's fragment
/// (never sent to the photo server). Most catalog photos are a bowl or plate on white and fill
/// the thumbnail as they are. Hark's build 124 review: Ground Turkey's photo, a pile of meat
/// with no dish, filled its tile edge to edge, and Black Pepper's showed a square card inside
/// the circle.
nonisolated enum IngredientPhotoFit: Equatable, Sendable {
    /// As it is.
    case asIs
    /// A photo with no dish: shown smaller, on a drawn plate like the other photos' own.
    case plate
    /// A photo on a square card: shown closer, so the card's edges fall outside the circle.
    case zoom

    init(url: URL?) {
        switch url?.fragment {
        case "fit=plate": self = .plate
        case "fit=zoom": self = .zoom
        default: self = .asIs
        }
    }

    /// The photo's scale in its tile.
    var photoScale: CGFloat {
        switch self {
        case .asIs: 1
        case .plate: 0.68
        case .zoom: 2.2
        }
    }

    /// How the photo meets its tile: a photo on a plate fits whole on it.
    var contentMode: ContentMode {
        self == .plate ? .fit : .fill
    }

    /// The drawn plate's share of the tile, or nil when there's none.
    var plateScale: CGFloat? {
        self == .plate ? 0.86 : nil
    }
}
