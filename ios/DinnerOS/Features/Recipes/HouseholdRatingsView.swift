import SwiftUI

/// Opens every member's rating of a recipe.
struct HouseholdRatingsRoute: Hashable {
    let recipeID: String
    let recipeName: String
}

/// Every household member's rating of one recipe, with the average.
struct HouseholdRatingsView: View {
    let route: HouseholdRatingsRoute

    @Environment(RecipeLibrary.self) private var library
    @Environment(AuthSession.self) private var session

    @State private var response: RatingListResponse?
    @State private var loadError: String?

    var body: some View {
        content
            .navigationTitle("Household Ratings")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let response {
            HouseholdRatingsList(
                recipeName: route.recipeName, response: response, currentUserID: session.currentUser?.id,
                refreshError: loadError
            )
            .refreshable { await load() }
        } else if let loadError {
            ContentUnavailableView {
                Label("Couldn’t Load Ratings", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                Button("Try Again") {
                    Task { await load() }
                }
                .buttonStyle(.dsPrimary(.small))
            }
        } else {
            ProgressView("Loading ratings…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        do {
            response = try await library.ratings(recipeID: route.recipeID)
            loadError = nil
        } catch is CancellationError {
            return
        } catch {
            loadError = HouseholdStore.message(for: error)
        }
    }
}

struct HouseholdRatingsList: View {
    let recipeName: String
    let response: RatingListResponse
    let currentUserID: String?
    var refreshError: String?

    var body: some View {
        List {
            if let refreshError {
                FormErrorLabel(message: refreshError)
            }
            Section {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(recipeName)
                        .font(.headline)
                    Text(RatingFormat.summary(response.householdRating) ?? RatingFormat.unrated)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .accessibilityLabel(RatingFormat.accessibilitySummary(response.householdRating))
                }
            }
            if response.items.isEmpty {
                ContentUnavailableView(
                    RatingFormat.unrated, systemImage: "star",
                    description: Text("Nobody in this household has rated this recipe.")
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(response.items) { item in
                        MemberRatingRow(item: item, isCurrentUser: item.rating.userID == currentUserID)
                    }
                } header: {
                    DSSectionHeader { Text("Members") }
                }
            }
        }
    }
}

/// A member's rating: name, stars, and when. A rating with more to say (tags, a comment, what
/// was wrong with an ingredient) opens to show it; one with only stars doesn't open.
private struct MemberRatingRow: View {
    let item: MemberRating
    let isCurrentUser: Bool

    @State private var isExpanded = false

    var body: some View {
        if item.rating.hasFeedback {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides what they said" : "Shows what they said")
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(isCurrentUser ? String(localized: "\(item.name) (You)") : item.name)
                    .font(.headline)
                Spacer(minLength: 8)
                StarsLabel(score: item.rating.score)
                if item.rating.hasFeedback {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DS.Colors.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
            }
            Text(item.rating.updatedAt.formatted(.relative(presentation: .named)))
                .font(.caption)
                .foregroundStyle(DS.Colors.secondaryText)
            if isExpanded {
                feedback
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, DS.Space.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if !item.rating.tags.isEmpty {
                FlowLayout(spacing: DS.Space.xs) {
                    ForEach(item.rating.tags) { tag in
                        TagChip(title: tag.title)
                            .font(.caption)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Tags: \(item.rating.tags.map(\.title).formatted(.list(type: .and)))")
            }
            ForEach(item.rating.ingredientFeedback, id: \.self) { line in
                Label(line, systemImage: "carrot")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !item.rating.comment.isEmpty {
                Text(item.rating.comment)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, DS.Space.hairline)
    }
}

#Preview {
    NavigationStack {
        HouseholdRatingsList(
            recipeName: RecipePreviewData.recipe.name, response: RecipePreviewData.ratings,
            currentUserID: HouseholdPreviewData.user.id
        )
        .navigationTitle("Household Ratings")
    }
}
