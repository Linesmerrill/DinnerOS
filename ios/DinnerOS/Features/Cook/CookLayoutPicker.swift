import SwiftUI

/// How the cooking screen lists ingredients.
enum CookIngredientLayout: String, CaseIterable, Identifiable {
    /// Grouped under the step that uses them, with how each is prepped.
    case byStep
    /// One list, the way the recipe card has it.
    case all
    var id: String { rawValue }
}

/// Two little drawings of the ingredient list to choose between, because "by step" and "all at
/// once" only make sense when you can see them.
struct CookLayoutPicker: View {
    @Binding var layout: CookIngredientLayout
    @Environment(\.dismiss) private var dismiss
    /// Step by Step or Recipe Card, on a phone; `nil` where the bar has that choice (an iPad).
    var stepsView: Binding<CookStepsView>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text("Show Ingredients")
                .font(.headline)
            HStack(spacing: DS.Space.m) {
                option(layout == .byStep, title: "By Step", pick: { layout = .byStep }) { miniByStep }
                option(layout == .all, title: "All Together", pick: { layout = .all }) { miniAll }
            }
            if let stepsView {
                Text("Show Steps")
                    .font(.headline)
                    .padding(.top, DS.Space.s)
                HStack(spacing: DS.Space.m) {
                    option(
                        stepsView.wrappedValue == .steps, title: "Step by Step",
                        pick: { pickSteps(.steps, in: stepsView) }
                    ) {
                        miniSteps
                    }
                    option(
                        stepsView.wrappedValue == .card, title: "Recipe Card", pick: { pickSteps(.card, in: stepsView) }
                    ) {
                        miniCard
                    }
                }
            }
        }
        .padding(18)
    }

    /// The whole screen changes with this pick, so the menu closes to show it.
    private func pickSteps(_ view: CookStepsView, in binding: Binding<CookStepsView>) {
        binding.wrappedValue = view
        dismiss()
    }

    private func option(
        _ selected: Bool, title: LocalizedStringKey, pick: @escaping () -> Void,
        @ViewBuilder drawing: () -> some View
    ) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { pick() }
        } label: {
            VStack(spacing: DS.Space.s) {
                drawing()
                    .padding(DS.Space.m)
                    .frame(width: 128, height: 128, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: DS.Radius.large).fill(DS.Colors.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.large)
                            .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2.5))
                Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// One step at a time, with a photo.
    private var miniSteps: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.3)).frame(width: 96, height: 40)
            ForEach(0..<3, id: \.self) { row in
                Capsule().fill(Color.secondary.opacity(0.45)).frame(width: [90, 70, 80][row], height: 5)
            }
        }
    }

    /// A grid of six steps, each a photo over a few lines.
    private var miniCard: some View {
        Grid(horizontalSpacing: 5, verticalSpacing: 6) {
            ForEach(0..<2, id: \.self) { _ in
                GridRow {
                    ForEach(0..<3, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 3) {
                            RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.3)).frame(height: 16)
                            Capsule().fill(Color.secondary.opacity(0.45)).frame(height: 3)
                            Capsule().fill(Color.secondary.opacity(0.45)).frame(width: 18, height: 3)
                        }
                        .frame(width: 30)
                    }
                }
            }
        }
    }

    /// Two step headings, each with a couple of rows under it.
    private var miniByStep: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(0..<2, id: \.self) { step in
                Text("Step \(step + 1)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                ForEach(0..<(step == 0 ? 2 : 3), id: \.self) { row in
                    line(width: [52, 40, 60][row])
                }
            }
        }
    }

    /// One long list.
    private var miniAll: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(0..<7, id: \.self) { row in
                line(width: [56, 44, 64, 38, 50, 60, 42][row])
            }
        }
    }

    private func line(width: CGFloat) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).stroke(Color.secondary, lineWidth: 1).frame(width: 8, height: 8)
            Capsule().fill(Color.secondary.opacity(0.45)).frame(width: width, height: 5)
        }
    }
}
