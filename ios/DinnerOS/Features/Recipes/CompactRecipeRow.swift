import SwiftUI

/// A search result as one short line (Merrill, build 128): a small square photo, the name, and
/// its time and rating, so a small iPhone shows six or more results. The Menu's search rows use
/// the same size (`MenuRecipeCard.Size.searchRow`); pickers put their own control after it.
struct CompactRecipeRow: View {
    let summary: RecipeSummary

    var body: some View {
        HStack(spacing: DS.Space.m) {
            RecipePhoto(
                url: summary.imageURL, aspectRatio: 1, pointWidth: DS.Size.searchThumbnail,
                cornerRadius: DS.Radius.medium, title: summary.name, showsTitle: false
            )
            .frame(width: DS.Size.searchThumbnail)
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(summary.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: DS.Space.m) {
                    if summary.isAddon {
                        Text("Add-on")
                    }
                    if let minutes = summary.displayMinutes, minutes > 0 {
                        Label(RecipeFormat.minutes(minutes), systemImage: "clock")
                    }
                    if let rating = MenuFormat.searchRowRating(summary.householdRating) {
                        Label(rating, systemImage: "star.fill")
                    }
                }
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("CompactRecipeRow")
    }
}
