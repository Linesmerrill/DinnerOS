import SwiftUI

/// The bar above the tab bar: how many meals the week has, a shortcut to the Shop tab, and the
/// grocery list.
struct MenuBottomBar: View {
    @Environment(PlanStore.self) private var plans
    @Environment(MenuStore.self) private var menu
    @Environment(PairingsStore.self) private var pairings
    @Environment(HouseholdStore.self) private var households
    /// `nil` outside the tab shell, where there is no Shop tab to switch to.
    @Environment(TabRouter.self) private var tabs: TabRouter?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Main meals and add-ons counted apart, so an add-on never reads as a sixth dinner.
    /// Grocery add-ons accepted from a suggestion count too.
    private var counts: MealCounts {
        let entries = plans.plan?.entries ?? []
        return menu.mealCounts(of: entries).addingGroceryAddOns(pairings.pairings.groceryItems, entries: entries)
    }

    private var canShop: Bool {
        tabs != nil && households.access?.can(.shoppingEdit) == true
    }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.sm))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.m))
        layout {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(MenuFormat.bottomBarTitle(counts: counts, timing: menu.selectedTiming))
                    .font(.headline)
                Text(plans.week.rangeLabel(weekStartsOn: plans.weekStartsOn))
                    .font(.caption)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
            .accessibilityElement(children: .combine)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            HStack(spacing: DS.Space.s) {
                if canShop {
                    Button {
                        tabs?.openShop(plans.week)
                    } label: {
                        Image(systemName: "cart")
                    }
                    .buttonStyle(.dsSecondary(.small))
                    .accessibilityLabel("Shop this week")
                }
                NavigationLink(value: GroceryListRoute(week: plans.week)) {
                    // Words give way before they break mid-word: "Grocery List", then "List",
                    // then the icon alone.
                    ViewThatFits(in: .horizontal) {
                        Text("Grocery List")
                        Label("List", systemImage: "list.bullet.clipboard")
                        Image(systemName: "list.bullet.clipboard")
                    }
                    .fontWeight(.semibold)
                    .lineLimit(1)
                }
                .accessibilityLabel("Grocery List")
                .buttonStyle(.dsPrimary(.small))
                .disabled(plans.plan == nil)
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

#Preview("Bottom bar") {
    NavigationStack {
        DS.Colors.groupedBackground
            .safeAreaInset(edge: .bottom, spacing: 0) { MenuBottomBar() }
    }
    .menuPreviewEnvironment()
}
