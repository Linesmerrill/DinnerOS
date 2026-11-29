import SwiftUI

/// The Change Product section of a Shop line's menu, like Skip It in the Recipe: a product for
/// one meal ("Just for Tacos", one per meal that uses it), or for every recipe. A meal's own
/// product can go back to the usual one.
struct ProductChangeMenuItems: View {
    let options: ProductChangeOptions
    let choose: (ProductChangeOptions.Option) -> Void
    var useUsual: (() -> Void)?

    var body: some View {
        Section("Change Product") {
            ForEach(options.justFor) { option in
                Button(option.title, systemImage: "fork.knife") { choose(option) }
            }
            Button(options.everyRecipe.title, systemImage: "arrow.triangle.2.circlepath") {
                choose(options.everyRecipe)
            }
            if options.usualKey != nil, let useUsual {
                Button("Use the Usual Product", systemImage: "arrow.uturn.backward", action: useUsual)
            }
        }
    }
}
