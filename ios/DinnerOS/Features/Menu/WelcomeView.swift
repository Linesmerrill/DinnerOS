import SwiftUI

/// A new member's first look: what DinnerOS does, in three lines, and a few ways to get
/// recipes. Everything here is optional; "Start Planning" just closes it.
struct WelcomeView: View {
    /// Whether the library already has recipes (a new household gets a starter set).
    let hasRecipes: Bool
    let canAddRecipe: Bool
    let choose: (Welcome.Choice) -> Void

    @Environment(\.dsSheetStyle) private var sheetStyle

    /// An iPad's sheet (and the Duo's full screen) keeps its size whatever the content: the
    /// sections spread out to fill it, instead of leaving about 140 empty points above Start
    /// Planning (Hark's build 124 review, iPad on its side).
    /// By the device, not the size class: inside an iPad's form sheet the width is compact.
    private var fills: Bool {
        sheetStyle == .cover || UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        Group {
            if fills {
                // The whole welcome with its sections spread out when it fits, else scrolling
                // (large text).
                ViewThatFits(in: .vertical) {
                    sections
                        .frame(maxHeight: .infinity, alignment: .top)
                    ScrollView { sections }
                }
            } else {
                ScrollView { sections }
            }
        }
        // The footer is the sheet's own color and spans its full width (build 121).
        .dsBottomBar {
            Button {
                choose(.startPlanning)
            } label: {
                Text("Start Planning")
            }
            .buttonStyle(.dsPrimary(fullWidth: true))
        }
        .interactiveDismissDisabled(false)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Image(systemName: "fork.knife.circle.fill")
                    .font(DS.Typography.largeTitle)
                    .imageScale(.large)
                    .foregroundStyle(DS.Colors.accent)
                    .accessibilityHidden(true)
                Text("Welcome to DinnerOS")
                    .font(DS.Typography.largeTitle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(
                    hasRecipes ? "Your recipe library is ready." : "Let’s get some recipes in."
                )
                .font(DS.Typography.subtitle)
                .foregroundStyle(DS.Colors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
            gap
            VStack(alignment: .leading, spacing: DS.Space.ml) {
                point("calendar", "Pick dinners for the week.")
                point("cart", "Get one grocery list for all of them.")
                point("frying.pan", "Cook step by step, with timers.")
            }
            gap
            VStack(spacing: DS.Space.sm) {
                option(
                    LocalizedStringKey(SharedRecipes.title), systemImage: SharedRecipes.systemImage,
                    detail: "Add recipes other households share.", choice: .browseShared)
                if canAddRecipe {
                    option(
                        "Add a Recipe", systemImage: "square.and.pencil",
                        detail: "Write your own or import one from a website.", choice: .addRecipe)
                }
            }
        }
        // The same side margins as the footer, so the cards and Start Planning line up.
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xxl)
        .dsReadableWidth()
    }

    /// The space between the sections: fixed on a phone, shared out to fill an iPad's sheet.
    @ViewBuilder
    private var gap: some View {
        if fills {
            Spacer(minLength: DS.Space.xxl)
        } else {
            Color.clear.frame(height: DS.Space.xxl)
        }
    }

    /// A line with its icon in the shared icon column, so the three lines start together.
    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        DSIconRow(systemImage: symbol) {
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Typography.body)
    }

    private func option(
        _ title: LocalizedStringKey, systemImage: String, detail: LocalizedStringKey, choice: Welcome.Choice
    ) -> some View {
        Button {
            choose(choice)
        } label: {
            HStack(spacing: DS.Space.m) {
                Image(systemName: systemImage)
                    .font(DS.Typography.subtitle)
                    .foregroundStyle(DS.Colors.accent)
                    .dsIconColumn()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.hairline) {
                    Text(title).font(DS.Typography.headline).foregroundStyle(Color.primary)
                    Text(detail).font(DS.Typography.subheadline).foregroundStyle(DS.Colors.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(DS.Typography.footnote.weight(.semibold))
                    .foregroundStyle(DS.Colors.quietText)
                    .accessibilityHidden(true)
            }
            .padding(DS.Space.ml)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.Colors.surface, in: .rect(cornerRadius: DS.Radius.large))
            // Outlined too: on a light sheet the fill alone barely shows.
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.large).strokeBorder(DS.Colors.cardStroke)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

#Preview("Welcome") {
    WelcomeView(hasRecipes: true, canAddRecipe: true) { _ in }
}

#Preview("Welcome, empty, large text") {
    WelcomeView(hasRecipes: false, canAddRecipe: true) { _ in }
        .environment(\.dynamicTypeSize, .accessibility2)
}
