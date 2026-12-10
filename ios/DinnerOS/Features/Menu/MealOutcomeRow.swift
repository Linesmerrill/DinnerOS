import SwiftUI

/// "Didn't make it?" on a planned meal whose night is over, and "I Made It" on one marked not
/// made.
///
/// A meal counts as made unless someone says otherwise: the server marks every unanswered meal
/// of a week made when the week ends, and next week's list already counts on it (decision 662).
/// So there's nothing to ask on the night, only a quiet way to say it didn't happen, which also
/// gives back what the meal took from the pantry. A night still ahead shows nothing.
///
/// It's the card's last line, lined up on the left (build 123 review, Hark's item 2: it sat at
/// the right edge of the first card, with an empty band beside it on the others).
struct MealOutcomeRow: View {
    let entry: PlanEntry
    /// A neighbour in the same row shows the row (`MealCardRows`): keep its one line, so the
    /// cards stay one height.
    var holdsSpace = false

    /// Whether the meal itself has something to show: an answer, or a night that's over.
    nonisolated static func shows(outcome: MealOutcome?, nightHasPassed: Bool) -> Bool {
        outcome != nil || nightHasPassed
    }

    /// What the row holds.
    enum Content: Equatable {
        /// "I Made It", for a meal marked not made.
        case madeIt
        /// "Didn't make it?" with its reasons.
        case didntMakeIt
        /// Its line kept empty: the night is ahead, and a neighbour shows the row.
        case heldSpace
        /// Nothing: the night is ahead, and no card beside it shows the row.
        case nothing
    }

    /// A meal marked not made on a day still ahead can't be made yet, so it offers nothing.
    nonisolated static func content(
        outcome: MealOutcome?, nightHasPassed: Bool, holdsSpace: Bool, dayIsAhead: Bool = false
    ) -> Content {
        if case .skipped = outcome {
            if !dayIsAhead { return .madeIt }
            return holdsSpace ? .heldSpace : .nothing
        }
        if shows(outcome: outcome, nightHasPassed: nightHasPassed) { return .didntMakeIt }
        return holdsSpace ? .heldSpace : .nothing
    }

    @Environment(PlanStore.self) private var plans
    @Environment(EventReporter.self) private var events
    @Environment(MealPlanner.self) private var planner
    @Environment(PantryStore.self) private var pantry
    @Environment(NotificationStore.self) private var notifications

    /// Shown instead of the buttons while the answer can still be taken back.
    @State private var undoable: EventReporter.EntryOutcome?
    /// This meal while what it leaves some of is asked about, after I Made It (build 124).
    @State private var makingEntry: PlanEntry?
    /// The delayed send, cancelled by Undo.
    @State private var send: Task<Void, Never>?

    private var outcome: EventReporter.EntryOutcome? { events.outcome(for: entry) }

    var body: some View {
        Group {
            if let undoable {
                undoRow(undoable)
            } else {
                switch Self.content(
                    outcome: outcome, nightHasPassed: MealNight.hasPassed(date: entry.date), holdsSpace: holdsSpace,
                    dayIsAhead: !events.canMarkMade(entry))
                {
                case .madeIt:
                    Button("I Made It", systemImage: "checkmark") {
                        // "Save the rest" or "Toss it" first, when there's anything to decide.
                        makingEntry = entry
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .didntMakeIt:
                    DidntMakeItMenu(entry: entry) { reason in
                        answer(.skipped(reason)) { events.recipeSkipped(entry, week: plans.week, reason: reason) }
                    } label: {
                        Text("Didn’t make it?")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .heldSpace:
                    Text("Didn’t make it?")
                        .hidden()
                        .accessibilityHidden(true)
                case .nothing:
                    EmptyView()
                }
            }
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .onDisappear {
            // The card scrolled away; the event still sends on the queue's own schedule.
            send = nil
        }
        .markMadeWithLeftovers($makingEntry) { entry, answers in
            answer(.cooked) { events.recipeCooked(entry, week: plans.week, leftovers: answers) }
        }
    }

    /// Undo is the whole reason an answer can be a single tap: the event is held for
    /// `EventReporter.undoWindow` before it is sent, so taking it back costs the API nothing and
    /// the pantry never changes for a tap made by mistake.
    private func undoRow(_ outcome: EventReporter.EntryOutcome) -> some View {
        HStack(spacing: DS.Space.s) {
            Label(title, systemImage: outcome == .cooked ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(DS.Colors.secondaryText)
            Spacer(minLength: 0)
            Button("Undo") {
                send?.cancel()
                send = nil
                events.undoOutcome(entryID: entry.id)
                undoable = nil
            }
            .buttonStyle(.dsSecondary(.small))
        }
    }

    private var title: String {
        switch undoable {
        case .cooked: String(localized: "Marked made")
        case .skipped: String(localized: "Marked not made")
        case nil: ""
        }
    }

    /// Records the answer, then waits out the undo window before sending it. Either answer
    /// changes the pantry when the API stores it — made takes the meal out, not made puts it
    /// back — so the pantry and the unread count are refreshed after that send.
    private func answer(_ recorded: EventReporter.EntryOutcome, record: () -> Void) {
        record()
        undoable = recorded
        send?.cancel()
        send = Task {
            try? await Task.sleep(for: .seconds(EventReporter.undoWindow))
            guard !Task.isCancelled else { return }
            undoable = nil
            await events.flush()
            await pantry.refresh()
            await notifications.refreshUnreadCount()
        }
    }
}

/// "Didn't Make It" with its reasons, and for this week's or a past meal, moving it to a week
/// it can still be made in. Shared by the card's row, its long-press menu, and the By Day list.
struct DidntMakeItMenu<MenuLabel: View>: View {
    let entry: PlanEntry
    let didntMakeIt: (SkipReason?) -> Void
    @ViewBuilder let label: () -> MenuLabel

    @Environment(PlanStore.self) private var plans
    @Environment(MealPlanner.self) private var planner

    var body: some View {
        Menu {
            if let later = laterWeek {
                // Didn't make it, but still will: the meat's in the freezer for next week.
                Section {
                    Button(laterTitle(later), systemImage: "calendar.badge.clock") {
                        Task { await planner.move(entry, toWeek: later) }
                    }
                    MoveToWeekMenu(entry: entry)
                }
            }
            Section {
                ForEach(SkipReason.allCases) { reason in
                    Button(reason.title) { didntMakeIt(reason) }
                }
                Button("No Reason") { didntMakeIt(nil) }
            } header: {
                DSSectionHeader { Text("Didn’t Make It") }
            }
        } label: {
            label()
        }
        .accessibilityLabel("Didn’t make \(entry.recipe.name)")
    }

    /// The week to make a meal in when it didn't get made: next week for this week's meal, this
    /// week for a past one. `nil` for a week still ahead, or when the meal can't move.
    private var laterWeek: ISOWeek? {
        guard plans.week <= plans.currentWeek, planner.canMoveToAnotherWeek(entry, isCooked: false) else { return nil }
        return planner.weeksToMoveTo.first
    }

    private func laterTitle(_ week: ISOWeek) -> String {
        week == plans.currentWeek ? String(localized: "Make It This Week") : String(localized: "Make It Next Week")
    }
}

#Preview("Night passed") {
    MealOutcomeRow(entry: PlanPreviewData.plan.entries[0])
        .padding(DS.Space.l)
        .menuPreviewEnvironment()
}
