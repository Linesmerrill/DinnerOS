import SwiftUI

/// The cooking steps as a member reads them: every ingredient the recipe lists is bold with
/// its amount, and anything spicy is bold, red, and flagged with a flame so the heat reads
/// without relying on colour.
///
/// The API decides the words (`RecipeInstructions`); this file decides only the type.

extension Color {
    /// Heat. Paired with a flame and bold weight, never the only signal.
    static let spicyIngredient = Color(.systemRed)
}

/// One step's text, composed from the server's segments.
struct InstructionStepText: View {
    let step: InstructionStep
    /// On the cooking screen, times in the step ("8-10 minutes") are tappable timers.
    var showsTimers = false
    /// On the recipe card: each sentence as written, on a bullet of its own, with a tip in green.
    var bulleted = false

    @Environment(\.cookPalette) private var palette

    var body: some View {
        // A step that is really several ("Heat the oil. • Stir in the garlic.") reads as separate
        // paragraphs, and a sentence that adds several things at once as a list under its verb.
        VStack(alignment: .leading, spacing: bulleted ? DS.Space.xs : DS.Space.sm) {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                switch run.block {
                case .prose(let segments) where bulleted:
                    // The bullet lies over the text's own margin, not beside it: a time in text set
                    // beside something reported its place off by that much, so a tap missed it.
                    composed(segments, timersBefore: run.timersBefore)
                        .foregroundStyle(StepBlocks.isTip(segments) ? palette.accent : palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, DS.Space.m)
                        .overlay(alignment: .topLeading) { Text(verbatim: "•") }
                case .prose(let segments):
                    composed(segments, timersBefore: run.timersBefore)
                        .fixedSize(horizontal: false, vertical: true)
                        // Each line rests whole above the recipe page's bottom fade or under
                        // it: a page that opens its steps by itself (an iPad in portrait) left
                        // "1 cup tomatoes" half faded (build 138's QA).
                        .dsRestText(.lines, font: .body)
                case .list(let lead, let items):
                    StepIngredientGroup(
                        lead: composed(lead, timersBefore: run.timersBefore),
                        items: items.map { Self.itemText($0, palette: palette) })
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(step.spokenText))
    }

    /// The stopwatch before a time: smaller on the card, where a tall one pushes its lines apart.
    private var glyph: Font { bulleted ? CookTimerText.cardGlyph : CookTimerText.glyph }

    /// The step's blocks in reading order, each with how many times came before it, so each
    /// block's times line up with the server's timers for the step.
    private var runs: [(block: StepBlock, timersBefore: Int)] {
        let segments = step.segments.isEmpty ? [InstructionSegment(kind: .text, text: step.text)] : step.segments
        var out: [(block: StepBlock, timersBefore: Int)] = []
        var timers = 0
        for block in bulleted ? StepBlocks.bullets(segments).map(StepBlock.prose) : StepBlocks.steps(segments) {
            out.append((block, timers))
            switch block {
            case .prose(let segments): timers += Self.timerCount(in: segments)
            case .list(let lead, let items): timers += Self.timerCount(in: lead + items.flatMap { $0 })
            }
        }
        return out
    }

    /// Whether any sentence of the step reads as a list under its verb.
    static func hasLists(_ step: InstructionStep) -> Bool {
        StepBlocks.hasList(step.segments.isEmpty ? [InstructionSegment(kind: .text, text: step.text)] : step.segments)
    }

    /// How many times the segments' text names.
    private static func timerCount(in segments: [InstructionSegment]) -> Int {
        segments.filter { !$0.isIngredient }.reduce(0) { $0 + CookDurations.find(in: $1.text).count }
    }

    /// One thing a list adds: its amount quiet, its name bold ("½ cup" rice), with any words
    /// before it ("a pinch of") as written.
    static func itemText(_ segments: [InstructionSegment], palette: CookPalette = .app) -> Text {
        segments.reduce(Text(verbatim: "")) { text, segment in
            guard segment.isIngredient, !segment.leftOut, !segment.spicy,
                let amount = segment.amount?.text ?? leadingAmount(segment.text),
                segment.text.hasPrefix(amount + " ")
            else { return text + Self.text(for: segment, palette: palette) }
            return text
                + Text(verbatim: RecipeFormat.unbrokenAmount(amount) + "\u{00A0}").foregroundStyle(
                    palette.secondaryText)
                + Text(verbatim: String(segment.text.dropFirst(amount.count + 1))).fontWeight(.semibold)
        }
    }

    /// The amount a step writes before a name the recipe doesn't list ("¾ cup" of "¾ cup
    /// water"), so it gets the same quiet amount as the others; `nil` when there's none.
    static func leadingAmount(_ text: String) -> String? {
        let pattern =
            #"^[0-9¼½¾⅓⅔⅛⅜⅝⅞]+(?:[./][0-9]+)?(?: ?[¼½¾⅓⅔⅛⅜⅝⅞])?"#
            + #"(?: (?:cups?|tsp|Tbsp|tbsp|oz|lbs?|g|kg|mL|ml|L|cloves?|cans?|pinch(?:es)?))?(?= )"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[range])
    }

    /// `Text` concatenation keeps one paragraph that wraps and scales with Dynamic Type.
    private func composed(_ segments: [InstructionSegment], timersBefore: Int = 0) -> Text {
        var text = Text(verbatim: "")
        var soFar = ""
        var timerIndex = timersBefore
        let names = step.segments.filter(\.isIngredient).map { $0.name ?? $0.text }
        for segment in segments {
            if segment.isTimer {
                // A time the card didn't write (a pan heating): a timer to tap on the cooking
                // screen, never words in the step.
                if showsTimers, let timer = segment.timer {
                    text = text + CookTimerText.chip(timer, step: step.index, color: palette.timer, glyph: glyph)
                }
            } else if segment.isIngredient {
                text = text + Self.text(for: segment, palette: palette)
            } else if showsTimers {
                // A time is named for what the sentence is cooking: "…breaking up meat, until
                // browned, 4-6 minutes" is a Beef timer, never the salt added along the way.
                let before = soFar
                // The server names the timer and says where to start it; the app's own reading
                // is the fallback for an older server.
                text =
                    text
                    + CookTimerText.text(
                        segment.text, step: step.index,
                        subject: { inSegment in
                            CookTimerSubject.pick(sentence: before + inSegment, ingredients: names)
                        },
                        server: { _, written in
                            defer { timerIndex += 1 }
                            guard step.timers.indices.contains(timerIndex), step.timers[timerIndex].text == written
                            else { return nil }
                            return step.timers[timerIndex]
                        }, color: palette.timer, glyph: glyph)
            } else {
                text = text + Self.text(for: segment, palette: palette)
            }
            soFar += segment.text
        }
        return text
    }

    static func text(for segment: InstructionSegment, palette: CookPalette = .app) -> Text {
        guard segment.isIngredient else { return Text(verbatim: RecipeFormat.unbroken(segment.text)) }
        // Left out: struck through and quiet, never removed, so the step still reads as written
        // and says the recipe calls for it.
        // Its amount stays on one line: "¼ cup parmesan" never ends a line at "¼" (Hark's review,
        // build 122 round 5).
        let written = RecipeFormat.unbroken(
            leadingAmount(segment.text).map {
                RecipeFormat.unbrokenAmount($0) + String(segment.text.dropFirst($0.count))
            } ?? segment.text)
        if segment.leftOut {
            return Text(verbatim: written).strikethrough().foregroundStyle(palette.secondaryText)
        }
        let named = Text(verbatim: written).fontWeight(.semibold)
        guard segment.spicy else { return named }
        // A flame and the weight carry the meaning; red only reinforces it.
        return Text(Image(systemName: "flame.fill")).foregroundStyle(palette.spice)
            + Text(verbatim: "\u{2009}")
            + named.foregroundStyle(palette.spice)
    }
}

/// "Combine:" and what goes in: one tight, left-aligned list under a thin rule that runs beside
/// every item. Columns spread items across an iPad's width ("2 Tbsp butter" far to the right)
/// and drew the rule beside the first column only, so it's one column everywhere.
struct StepIngredientGroup: View {
    let lead: Text
    let items: [Text]

    @Environment(\.cookPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            lead
                .fixedSize(horizontal: false, vertical: true)
                .dsRestText(.lines, font: .body)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                ForEach(items.indices, id: \.self) { i in
                    items[i]
                        .fixedSize(horizontal: false, vertical: true)
                        .dsRestText(.lines, font: .body)
                }
            }
            .padding(.leading, DS.Space.m)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(palette.accent)
                    .frame(width: DS.Space.hairline)
            }
            .padding(.leading, DS.Space.xxs)
        }
    }
}

/// A step: its number, its text, any substitution notes, and its photo.
struct InstructionStepRow: View {
    let step: InstructionStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Text(step.index.formatted())
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(minWidth: 20, alignment: .trailing)
                .accessibilityLabel("Step \(step.index)")
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                InstructionStepText(step: step)
                    .opacity(step.leftOut ? 0.6 : 1)
                if step.leftOut {
                    Label("Nothing to do here. You skip everything in this step.", systemImage: "forward")
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                ForEach(step.notes) { note in
                    InstructionNoteLabel(note: note)
                }
                if let url = step.imageURL {
                    RecipePhoto(url: url, aspectRatio: 16.0 / 9.0, pointWidth: 340, cornerRadius: DS.Radius.medium)
                }
            }
        }
    }
}

/// Under the steps, as on the meal-kit card: how hot to cook the meat and seafood in it.
struct SafeTemperaturesFooter: View {
    let instructions: RecipeInstructions

    @Environment(\.cookPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if !instructions.safeTemperatures.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Label("Cook To", systemImage: "thermometer.medium")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(instructions.safeTemperatures) { temperature in
                    Text(temperature.text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !instructions.safeTemperaturesSource.isEmpty {
                    Text(instructions.safeTemperaturesSource)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Space.m)
            .background(palette.panel(colorScheme), in: .rect(cornerRadius: DS.Radius.medium))
            .accessibilityElement(children: .combine)
        }
    }
}

/// "Instead of 1 tbsp Tex-Mex Paste, use 2 tsp tomato paste and ½ tsp chili powder."
struct InstructionNoteLabel: View {
    let note: InstructionNote

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.cookPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xxs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Space.xs))
        layout {
            Image(systemName: note.isLeftOut ? "minus.circle" : "arrow.triangle.swap")
                .foregroundStyle(palette.isCard ? AnyShapeStyle(palette.accent) : AnyShapeStyle(.tint))
                .accessibilityHidden(true)
            Text(note.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(palette.secondaryText)
        .padding(DS.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panel(colorScheme), in: .rect(cornerRadius: DS.Radius.medium))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(note.isLeftOut ? "Skipped. \(note.text)" : "Substitution. \(note.text)")
    }
}

/// What the household is cooking with instead of the card's blends and sauces, under the
/// steps, with a way into the setup screen for anything nobody has chosen yet.
struct InstructionSubstitutionsFooter: View {
    let instructions: RecipeInstructions
    let chooseSpecialty: ((InstructionSpecialtyRef) -> Void)?

    var body: some View {
        if !instructions.substitutions.isEmpty || !instructions.unchosenSpecialties.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                Text("Your Substitutes")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(instructions.substitutions) { substitution in
                    Text(substitution.isDefaultChoice ? "\(substitution.text) (your default)" : substitution.text)
                        .font(.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(instructions.unchosenSpecialties) { specialty in
                    unchosenRow(specialty)
                }
            }
            .padding(.top, DS.Space.xxs)
        }
    }

    @ViewBuilder
    private func unchosenRow(_ specialty: InstructionSpecialtyRef) -> some View {
        let text = Text("\(specialty.name): no swap chosen, so the steps match the recipe card.")
            .font(.footnote)
            .foregroundStyle(DS.Colors.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        if let chooseSpecialty {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                text
                Button("Choose") { chooseSpecialty(specialty) }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }
        } else {
            text
        }
    }
}

#Preview("Step") {
    let segments = [
        InstructionSegment(kind: .text, text: "Whisk "),
        InstructionSegment(
            kind: .ingredient, text: "2 tbsp gochujang", name: "Gochujang",
            amount: InstructionAmount(quantity: "2", quantityValue: 2, unit: "tbsp", text: "2 tbsp"), spicy: true),
        InstructionSegment(kind: .text, text: " into "),
        InstructionSegment(
            kind: .ingredient, text: "1 tbsp Tomato Paste", name: "Tomato Paste", substituted: true,
            specialtyID: "tex-mex-paste", specialtyName: "Tex-Mex Paste"),
        InstructionSegment(kind: .text, text: ", then simmer."),
    ]
    let note = InstructionNote(
        kind: "substitution", specialtyID: "tex-mex-paste",
        text: "Instead of 1 tbsp Tex-Mex Paste, use 2 tsp Tomato Paste and ½ tsp Chili Powder.")
    return ScrollView {
        InstructionStepRow(
            step: InstructionStep(
                index: 1, text: "Whisk 2 tbsp gochujang into 1 tbsp Tomato Paste, then simmer.",
                originalText: "Whisk the gochujang into the Tex-Mex Paste, then simmer.",
                segments: segments, notes: [note])
        )
        .padding(DS.Space.l)
    }
}
