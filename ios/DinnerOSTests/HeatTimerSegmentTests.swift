import Foundation
import Testing

@testable import DinnerOS

/// A pan heating with no time in the card's words comes from the server as a "timer" segment with
/// no text: a timer to tap, never words in the step (build 138, Merrill's iPad).
@MainActor
struct HeatTimerSegmentTests {
    private let json = """
        {"index": 3, "text": "Heat a drizzle of oil in a large pan over medium-high heat. Add onion.",
         "segments": [
           {"kind": "text", "text": "Heat a drizzle of "},
           {"kind": "ingredient", "text": "oil", "name": "Olive Oil"},
           {"kind": "text", "text": " in a large pan over medium-high heat"},
           {"kind": "timer", "text": "", "timer": {"text": "5 minutes", "lowSeconds": 300, "highSeconds": 300,
             "startSeconds": 300, "subject": "Heat Pan"}},
           {"kind": "text", "text": ". Add "},
           {"kind": "ingredient", "text": "onion", "name": "Onion"},
           {"kind": "text", "text": "."}
         ],
         "notes": [], "timers": []}
        """

    private func step() throws -> InstructionStep {
        try JSONDecoder().decode(InstructionStep.self, from: Data(json.utf8))
    }

    @Test func aTimerSegmentDecodesWithItsTimer() throws {
        let step = try step()
        let timers = step.segments.filter(\.isTimer)
        #expect(timers.count == 1)
        #expect(timers.first?.timer?.startSeconds == 300)
        #expect(timers.first?.timer?.subject == "Heat Pan")
        // No words of its own: the segments still read as the step.
        #expect(step.segments.map(\.text).joined() == step.text)
    }

    @Test func theChipSaysWhatItsFor() {
        let timer = InstructionTimer(
            text: "5 minutes", lowSeconds: 300, highSeconds: 300, startSeconds: 300, subject: "Heat Pan")
        #expect(InstructionTimer.chipText(timer) == "Heat pan, 5 min")
    }

    @Test func theTimerStaysInItsSentence() throws {
        let step = try step()
        let sentences = StepBlocks.paragraphs(step.segments).flatMap(StepBlocks.sentences)
        #expect(sentences.count == 2)
        #expect(sentences.first?.contains(where: \.isTimer) == true)
        #expect(sentences.first?.map(\.text).joined() == "Heat a drizzle of oil in a large pan over medium-high heat. ")
        let blocks = StepBlocks.paragraphs(step.segments).flatMap(StepBlocks.blocks)
        let kept = blocks.flatMap { block -> [InstructionSegment] in
            switch block {
            case .prose(let segments): segments
            case .list(let lead, let items): lead + items.flatMap { $0 }
            }
        }
        #expect(kept.filter(\.isTimer).count == 1)
    }

    @Test func theChipOpensAHeatPanTimer() throws {
        let timer = InstructionTimer(
            text: "5 minutes", lowSeconds: 300, highSeconds: 300, startSeconds: 300, subject: "Heat Pan")
        let url = try #require(
            CookTimerText.url(
                step: 3, lowSeconds: timer.lowSeconds, highSeconds: timer.highSeconds, subject: timer.subject,
                start: timer.startSeconds))
        let request = try #require(CookTimerText.request(from: url))
        #expect(request.subject == "Heat Pan")
        #expect(request.lowSeconds == 300)
        #expect(request.startSeconds == 300)
    }

    @Test func spokenStepNamesTheTimer() throws {
        #expect(try step().spokenText.contains("heat Heat pan, 5 min."))
    }

    /// A segment kind this build doesn't know reads as text, so a newer server never blanks a step.
    @Test func anUnknownKindIsStillText() throws {
        let segment = try JSONDecoder().decode(
            InstructionSegment.self, from: Data(#"{"kind": "sparkle", "text": "Stir."}"#.utf8))
        #expect(segment.kind == .text)
        #expect(!segment.isTimer)
    }
}
