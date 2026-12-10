import SwiftUI

/// Household > Hidden Recipes (build 124): the recipes this household hid or reported in Shared
/// Recipes, each with Unhide. The server keeps the list, so every member's devices agree, and
/// the words come from it; the ones here are for an older API or a first load offline.
struct HiddenRecipesView: View {
    @Environment(DiscoverStore.self) private var discover
    @Environment(HouseholdStore.self) private var households

    private var list: CatalogHiddenList? { discover.hiddenList }
    private var recipes: [HiddenCatalogRecipe] { list?.recipes ?? [] }

    var body: some View {
        List {
            if !recipes.isEmpty {
                Section {
                    ForEach(recipes) { recipe in
                        HiddenRecipeRow(recipe: recipe) {
                            Task { await discover.unhide(recipe) }
                        }
                    }
                } footer: {
                    DSSectionFooter {
                        Text(
                            list?.footer
                                ?? String(
                                    localized:
                                        "Recipes you hid or reported in Shared Recipes. Everyone in your household stops seeing them."
                                ))
                    }
                }
            }
        }
        .overlay { emptyState }
        // The list draws nothing of its own, so the grouped gray shows whether it has rows or
        // not. Empty, it drew a white panel between gray strips on an iPad (Hark's build 136
        // review, item 17).
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, DS.Size.tabBarScrimFade, for: .scrollContent)
        .dsReadableForm()
        .tabBarEdge(DS.Colors.groupedBackground)
        .navigationTitle(list?.title ?? String(localized: "Hidden Recipes"))
        .refreshable { await discover.loadHidden() }
        .task(id: households.current?.household.id) {
            guard let id = households.current?.household.id else { return }
            await discover.loadHidden(householdID: id)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let list, list.recipes.isEmpty {
            ContentUnavailableView(
                list.emptyTitle ?? String(localized: "No Hidden Recipes"), systemImage: "eye.slash",
                description: Text(
                    list.emptyText ?? String(localized: "Recipes you hide in Shared Recipes show up here."))
            )
            .accessibilityIdentifier("HiddenRecipes.empty")
        } else if list == nil, let error = discover.hiddenError {
            ContentUnavailableView {
                Label("Couldn’t Load These", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") {
                    Task { await discover.loadHidden() }
                }
                .buttonStyle(.dsPrimary(.small))
            }
        } else if list == nil {
            ProgressView()
        }
    }
}

/// One hidden recipe: its photo, its name, and Unhide.
private struct HiddenRecipeRow: View {
    let recipe: HiddenCatalogRecipe
    let unhide: () -> Void

    @ScaledMetric(relativeTo: .body) private var photoWidth: CGFloat = 56

    var body: some View {
        HStack(spacing: DS.Space.m) {
            RecipeImage(url: recipe.imageURL, pointWidth: photoWidth, title: recipe.name)
                .frame(width: photoWidth)
                .clipShape(.rect(cornerRadius: DS.Radius.small))
                .accessibilityHidden(true)
            Text(recipe.name)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Unhide", action: unhide)
                .buttonStyle(.dsSecondary(.small))
                .accessibilityLabel(Text("Unhide \(recipe.name)"))
                .accessibilityIdentifier("HiddenRecipe.unhide")
        }
        .accessibilityElement(children: .contain)
    }
}
