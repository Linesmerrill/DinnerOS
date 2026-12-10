import SwiftUI

#if canImport(UIKit)
    import UIKit
#endif

/// Drives "Add to Reminders", "Send to AnyList", Share, and Copy for one week's grocery list.
///
/// Every action reports one short line and nothing blocks the list. Share and Copy use
/// `GroceryListText`, the same formatter the Grocery List screen's Share button uses, so all
/// three produce identical text, grouped by aisle with amounts in kitchen units. Reminders and
/// the list apps use `GroceryReminderPlan.drafts`, so they leave out the same lines in the same
/// order.
@MainActor
@Observable
final class GroceryExportController {
    /// Which Reminders list the week's items go to, asked each time once access is on.
    struct ListPicker: Identifiable, Equatable {
        let drafts: [GroceryReminderDraft]
        /// Groceries first, then the member's own lists.
        let lists: [String]
        var selected: String

        var id: String { "reminders-list" }

        /// The first few reminders, as they'll appear.
        var preview: [GroceryReminderDraft] { Array(drafts.prefix(Self.previewCount)) }
        /// How many aren't in the preview.
        var moreCount: Int { max(drafts.count - Self.previewCount, 0) }

        static let previewCount = 4
    }

    /// What "Send to <app>" puts on the clipboard, and the guide to pasting it, shown every
    /// time before anything is copied.
    struct ListAppHandoff: Identifiable, Equatable {
        let app: GroceryListApp
        /// The lines still to buy, the same drafts the Reminders export would write.
        let drafts: [GroceryReminderDraft]

        var id: String { app.id }

        /// Exactly what goes on the clipboard.
        var text: String { GroceryListAppPlan.text(for: drafts, app: app) }
        /// The first few items, as they'll paste.
        var preview: [String] { Array(GroceryListAppPlan.lines(for: drafts, app: app).prefix(Self.previewCount)) }
        /// How many items aren't in the preview.
        var moreCount: Int { max(drafts.count - Self.previewCount, 0) }

        static let previewCount = 4
    }

    /// The `UserDefaults` key holding the Reminders list picked last on this device.
    static let lastListKey = "groceryExport.remindersList"

    /// For example "Added 14 items to Groceries".
    private(set) var message: String?
    private(set) var errorMessage: String?
    private(set) var isWorking = false
    /// The member denied access, so only Settings can undo it.
    var showsAccessDenied = false
    /// The Reminders list picker, while it's showing.
    var listPicker: ListPicker?
    /// The guide to pasting into a list app, while it's showing.
    var listAppGuide: ListAppHandoff?

    @ObservationIgnored private let export: GroceryRemindersExport
    /// The `UserDefaults` suite, `nil` for standard. A name rather than the object, which isn't
    /// `Sendable`, so the initializer can stay `nonisolated`.
    @ObservationIgnored private let defaultsSuite: String?

    private var defaults: UserDefaults {
        defaultsSuite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// `nonisolated` so a SwiftUI view can build one in a `@State` initializer.
    nonisolated init(remindersStore: any GroceryRemindersStore, defaultsSuite: String? = nil) {
        export = GroceryRemindersExport(store: remindersStore)
        self.defaultsSuite = defaultsSuite
    }

    /// The Reminders list picked last on this device, if any.
    var lastList: String? {
        defaults.string(forKey: Self.lastListKey)
    }

    /// Add to Reminders: asks for Reminders access the first time, then which list the week's
    /// unchecked lines go to (Groceries, or one of the member's own). A denied access says how
    /// to turn it on in Settings.
    func addToReminders(list: GroceryList, checked: Set<String>) async {
        let drafts = GroceryReminderPlan.drafts(for: list, checked: checked)
        guard !drafts.isEmpty else {
            report(error: String(localized: "Nothing to add: every item is checked off."))
            return
        }
        isWorking = true
        defer { isWorking = false }
        message = nil
        errorMessage = nil
        do {
            guard try await export.requestAccess() == .granted else {
                reportAccessDenied()
                return
            }
            let lists = try export.listChoices()
            listPicker = ListPicker(
                drafts: drafts, lists: lists, selected: GroceryReminderPlan.initialChoice(in: lists, last: lastList))
        } catch {
            handle(error)
        }
    }

    /// The picker's Add button: the items go to the picked list, made when it isn't there yet.
    /// Items already waiting in that list aren't added again.
    func finish(_ picker: ListPicker) async {
        listPicker = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let count = try await export.export(picker.drafts, to: picker.selected)
            defaults.set(picker.selected, forKey: Self.lastListKey)
            report(added: count, to: picker.selected)
        } catch {
            handle(error)
        }
    }

    /// Puts the same text on the clipboard that Share sends.
    func copy(_ text: String) {
        write(text)
        report(message: String(localized: "Grocery list copied"))
    }

    /// Shows the guide to pasting the week's unchecked lines into `app`, every time: testers
    /// tapped Send, saw nothing happen, and pasted the list into one item. Nothing is copied
    /// until the member taps the guide's button.
    ///
    /// With nothing left to buy the guide still opens and says so: an error line alone didn't
    /// show on the Grocery List screen, so the tap looked like it did nothing.
    func send(list: GroceryList, checked: Set<String>, to app: GroceryListApp) {
        listAppGuide = ListAppHandoff(app: app, drafts: GroceryReminderPlan.drafts(for: list, checked: checked))
    }

    /// The guide's Copy button: the lines go on the clipboard, one item per line. The guide
    /// opens the app itself once the member has seen "List copied".
    func copyForListApp(_ handoff: ListAppHandoff) {
        write(handoff.text)
        report(message: String(localized: "List copied"))
    }

    private func write(_ text: String) {
        Clipboard.copy(text)
    }

    func dismissMessage() {
        message = nil
        errorMessage = nil
    }

    private func handle(_ error: any Error) {
        switch error {
        case GroceryRemindersError.accessDenied:
            reportAccessDenied()
        case GroceryRemindersError.nothingToAdd:
            report(error: String(localized: "Nothing to add: every item is checked off."))
        case is CancellationError:
            return
        default:
            report(error: String(localized: "Couldn’t add to Reminders. Try again."))
        }
    }

    private func report(added count: Int, to list: String) {
        let text =
            switch count {
            case 0: String(localized: "\(list) already has everything")
            case 1: String(localized: "Added 1 item to \(list)")
            default: String(localized: "Added \(count) items to \(list)")
            }
        report(message: text)
    }

    /// Access is off: the alert with Open Settings, and the same words under the actions, so
    /// they're still there if the alert can't show over another sheet.
    private func reportAccessDenied() {
        showsAccessDenied = true
        report(error: String(localized: "Reminders is off for this app. Turn it on in Settings."))
    }

    private func report(message text: String) {
        errorMessage = nil
        message = text
        AccessibilityNotification.Announcement(text).post()
    }

    private func report(error text: String) {
        message = nil
        errorMessage = text
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The export actions, shared by Send List and the Grocery List screen's menu.
struct GroceryExportActions: View {
    let controller: GroceryExportController
    let model: GroceryListModel
    /// `false` where a Share button already sits next to the menu, so it isn't offered twice.
    var includesShare = true

    private var text: String? {
        model.plainText()
    }

    var body: some View {
        Button {
            guard let list = model.list else { return }
            Task { await controller.addToReminders(list: list, checked: model.checked) }
        } label: {
            Label("Add to Reminders", systemImage: "list.bullet.clipboard")
        }
        .disabled(model.list == nil || controller.isWorking)

        ForEach(GroceryListApp.all) { app in
            Button {
                guard let list = model.list else { return }
                controller.send(list: list, checked: model.checked, to: app)
            } label: {
                Label("Send to \(app.name)", systemImage: app.systemImage)
            }
            .disabled(model.list == nil || controller.isWorking)
        }

        if let text {
            if includesShare {
                ShareLink(
                    item: text,
                    subject: Text("Grocery List"),
                    // The app's icon in the share sheet's header, not a blank placeholder
                    // (Hark's build 136 review).
                    preview: SharePreview(
                        Text("Grocery List: \(model.week.rangeLabel(weekStartsOn: model.weekStartsOn))"),
                        image: Image(GroceryShareText.previewImageName))
                ) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
            Button {
                controller.copy(text)
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
    }
}

/// "Send List" on the Shop tab: the week's grocery list out to Reminders, AnyList, the share
/// sheet, or the clipboard. Near the top of Shop for every household (Merrill, build 123: he
/// looked for it and couldn't find it under a store household's list): a full-width button for
/// a household that doesn't order from a store here, and a plain row for one that does, so it
/// doesn't compete with the store's own button.
struct SendListSection: View {
    /// The week Send List opens on.
    let week: ISOWeek
    /// Said under the button: why it's there.
    var footer: LocalizedStringKey?
    /// A plain list row with a line under its name, for a household that orders from a store.
    var isRow = false

    @State private var isOpen = false

    var body: some View {
        Section {
            if isRow {
                Button {
                    isOpen = true
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: DS.Space.hairline) {
                            // In the text's color, not the tint: the green is the store's own
                            // action's, just under it.
                            Text("Send List")
                                .foregroundStyle(Color.primary)
                            Text("To Reminders, AnyList, or anywhere")
                                .font(.footnote)
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                    } icon: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .accessibilityIdentifier("SendList")
                .dsSheet(isPresented: $isOpen) {
                    SendListSheet(initialWeek: week)
                }
            } else {
                button
            }
        } footer: {
            DSSectionFooter {
                if let footer {
                    Text(footer)
                        .dsRestText(.lines, font: .footnote)
                }
            }
        }
    }

    private var button: some View {
        Button {
            isOpen = true
        } label: {
            Label("Send List", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.dsSecondary(fullWidth: true))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("SendList")
        // On the row, not the section: a sheet on a list section never opened.
        .dsSheet(isPresented: $isOpen) {
            SendListSheet(initialWeek: week)
        }
    }
}

/// The Send List sheet: which week, how many items, and the four ways to send it.
struct SendListSheet: View {
    let initialWeek: ISOWeek

    @Environment(PlanStore.self) private var plans
    @Environment(ShoppingStore.self) private var shopping
    @Environment(PantryStore.self) private var pantry
    @Environment(SpecialtyStore.self) private var specialties
    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss

    @State private var week: ISOWeek?
    @State private var model: GroceryListModel?
    @State private var controller = GroceryExportController(remindersStore: EventKitRemindersStore())

    private var shownWeek: ISOWeek { week ?? initialWeek }

    /// This week and next, and the week Send List was opened on when it's neither.
    private var weeks: [ISOWeek] {
        let current = shopping.currentWeek
        var weeks = [current, current.next]
        if !weeks.contains(initialWeek) { weeks.append(initialWeek) }
        return weeks
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Week", selection: Binding(get: { shownWeek }, set: { week = $0 })) {
                        ForEach(weeks, id: \.self) { week in
                            Text(weekName(week)).tag(week)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("SendListWeek")
                } footer: {
                    DSSectionFooter {
                        Text(summary)
                            .accessibilityIdentifier("SendListSummary")
                    }
                }
                if let model {
                    Section {
                        GroceryExportActions(controller: controller, model: model)
                    } footer: {
                        if let message = controller.message {
                            Label(message, systemImage: "checkmark.circle.fill")
                        } else if let errorMessage = controller.errorMessage {
                            FormErrorLabel(message: errorMessage)
                        }
                    }
                }
            }
            .dsReadableForm()
            .navigationTitle("Send List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .groceryExportPrompts(controller)
            .task(id: shownWeek) {
                #if DEBUG
                    QARemindersReset.clearIfAsked()
                #endif
                guard
                    let made = plans.makeGroceryList(
                        week: shownWeek, purchases: pantry, specialties: specialties,
                        canAddToPantry: households.access?.can(.pantryEdit) == true)
                else {
                    model = nil
                    return
                }
                controller.dismissMessage()
                model = made
                await made.load()
            }
        }
    }

    private func weekName(_ week: ISOWeek) -> String {
        switch week {
        case shopping.currentWeek: String(localized: "This Week")
        case shopping.currentWeek.next: String(localized: "Next Week")
        default: week.rangeLabel(weekStartsOn: shopping.weekStartsOn)
        }
    }

    /// "Dec 1 – 7: 14 items to buy", or why there's nothing to send yet.
    private var summary: String {
        let range = shownWeek.rangeLabel(weekStartsOn: shopping.weekStartsOn)
        guard let model else { return range }
        switch model.phase {
        case .idle, .loading:
            return String(localized: "\(range): loading the list…")
        case .failed(let message):
            return message
        case .loaded:
            let count = model.list.map { GroceryReminderPlan.drafts(for: $0, checked: model.checked).count } ?? 0
            switch count {
            case 0: return String(localized: "\(range): nothing to buy right now")
            case 1: return String(localized: "\(range): 1 item to buy")
            default: return String(localized: "\(range): \(count) items to buy")
            }
        }
    }
}

/// The Reminders list picker and the access alert, attached wherever the actions are shown.
struct GroceryExportPrompts: ViewModifier {
    let controller: GroceryExportController

    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .dsSheet(
                item: Binding(
                    get: { controller.listPicker },
                    set: { controller.listPicker = $0 })
            ) { pending in
                RemindersListPickerSheet(picker: pending) { chosen in
                    Task { await controller.finish(chosen) }
                }
            }
            .dsSheet(
                item: Binding(
                    get: { controller.listAppGuide },
                    set: { controller.listAppGuide = $0 })
            ) { pending in
                ListAppGuideSheet(handoff: pending) {
                    controller.copyForListApp(pending)
                }
            }
            .alert(
                "Reminders Access Is Off",
                isPresented: Binding(
                    get: { controller.showsAccessDenied },
                    set: { isPresented in
                        if !isPresented { controller.showsAccessDenied = false }
                    })
            ) {
                #if canImport(UIKit)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                #endif
                Button("Not Now", role: .cancel) {}
            } message: {
                Text(
                    "To add your list to Reminders, turn on Reminders for this app in Settings. Share and Copy work without it."
                )
            }
    }
}

/// Which Reminders list the week's items go to: Groceries first, then the member's own lists,
/// with the first few items as they'll look.
private struct RemindersListPickerSheet: View {
    @State var picker: GroceryExportController.ListPicker
    let add: (GroceryExportController.ListPicker) -> Void

    @Environment(\.dismiss) private var dismiss

    private var buttonTitle: String {
        picker.drafts.count == 1
            ? String(localized: "Add 1 Item") : String(localized: "Add \(picker.drafts.count) Items")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(picker.lists, id: \.self) { list in
                        Button {
                            picker.selected = list
                        } label: {
                            HStack {
                                Text(list)
                                    .foregroundStyle(Color.primary)
                                Spacer()
                                if list == picker.selected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityAddTraits(list == picker.selected ? .isSelected : [])
                    }
                } header: {
                    DSSectionHeader {
                        Text("Add to This List")
                    }
                } footer: {
                    DSSectionFooter {
                        Text("Items already in the list aren’t added twice.")
                    }
                }
                Section {
                    ForEach(Array(picker.preview.enumerated()), id: \.offset) { _, draft in
                        Label {
                            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                                Text(draft.title)
                                if let notes = draft.notes {
                                    Text(notes)
                                        .font(.footnote)
                                        .foregroundStyle(DS.Colors.secondaryText)
                                }
                            }
                        } icon: {
                            Image(systemName: "circle")
                                .foregroundStyle(DS.Colors.secondaryText)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if picker.moreCount > 0 {
                        Text("and \(picker.moreCount) more")
                            .font(.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                } header: {
                    DSSectionHeader {
                        Text("Preview")
                    }
                }
            }
            .navigationTitle("Add to Reminders")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            // The list's own background under the button, and a soft fade above it over the
            // preview: a solid footer of another color cut "1 Lemon" with a hard edge (Hark's
            // build 136 review).
            .scrollContentBackground(.hidden)
            .background(DS.Colors.groupedBackground)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    dismiss()
                    add(picker)
                } label: {
                    Text(buttonTitle)
                }
                .buttonStyle(.dsPrimary(fullWidth: true))
                .padding(DS.Space.l)
                .dsReadableWidth()
                .background(DS.Colors.groupedBackground)
                .dsEdgeFade(.top, color: DS.Colors.groupedBackground)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Shown every time "Send to <app>" is tapped: how to paste the list there, step by step with
/// a picture of each screen, then one button that copies the list and opens the app.
struct ListAppGuideSheet: View {
    let handoff: GroceryExportController.ListAppHandoff
    let copy: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    private var app: GroceryListApp { handoff.app }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Text("Your list is pasted in all at once, so every item lands on its own line.")
                        .foregroundStyle(DS.Colors.secondaryText)
                    if app == .anyList {
                        Label(
                            "Don’t use AnyList Recipe Import from the share sheet. It reads your list as a recipe.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                    }
                    ForEach(Array(app.guide.enumerated()), id: \.offset) { index, step in
                        ListAppGuideStepView(number: index + 1, step: step)
                    }
                }
                .padding(.horizontal, DS.Space.xl)
                .padding(.vertical, DS.Space.l)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Add Your List to \(app.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: DS.Space.s) {
                    if handoff.drafts.isEmpty {
                        Text("Nothing to copy yet. Add recipes to this week, or uncheck items you still need.")
                            .font(.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        copyAndOpen()
                    } label: {
                        Text("Copy List and Open \(app.name)")
                    }
                    .buttonStyle(.dsPrimary(fullWidth: true))
                    .disabled(copied || handoff.drafts.isEmpty)
                }
                .padding(DS.Space.l)
                .dsReadableWidth()
                .background(DS.Colors.barBackground)
                .overlay(alignment: .top) { Divider() }
            }
        }
    }

    private func copyAndOpen() {
        copy()
        copied = true
        Task {
            // Long enough to see the Copied HUD before the other app takes over.
            try? await Task.sleep(for: CopiedHUD.duration)
            open()
            copied = false
        }
    }

    private func open() {
        #if canImport(UIKit)
            if let launch = app.launchURL, UIApplication.shared.canOpenURL(launch) {
                openURL(launch)
                return
            }
        #endif
        if let store = app.appStoreURL { openURL(store) }
    }
}

/// One numbered step: the number, what to do, and the picture of that screen.
private struct ListAppGuideStepView: View {
    let number: Int
    let step: GroceryListAppGuideStep

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                Text("\(number)")
                    .font(.headline)
                    .foregroundStyle(DS.Colors.onAccent)
                    .frame(minWidth: DS.Size.iconColumn, minHeight: DS.Size.iconColumn)
                    .background(Circle().fill(DS.Colors.accent))
                    .accessibilityHidden(true)
                Text(step.text)
                    .font(.body.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Step \(number). ") + Text(step.text))
            Image(step.imageName)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: DS.Radius.medium))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.medium).strokeBorder(Color(.separator)))
                .accessibilityLabel(Text(step.imageDescription))
        }
    }
}

extension View {
    /// The access and Replace-or-Add prompts for `controller`.
    func groceryExportPrompts(_ controller: GroceryExportController) -> some View {
        modifier(GroceryExportPrompts(controller: controller))
    }
}

/// A Reminders store that does nothing, so previews never touch the real database.
@MainActor
private final class PreviewRemindersStore: GroceryRemindersStore {
    var access: GroceryRemindersAccess { .notDetermined }
    func requestAccess() async throws -> GroceryRemindersAccess { .denied }
    func listTitles() throws -> [String] { [] }
    func listID(titled title: String) throws -> String? { nil }
    func makeList(titled title: String) throws -> String { "preview" }
    func openTitles(inListWithID id: String) async throws -> Set<String> { [] }
    func addReminders(_ drafts: [GroceryReminderDraft], toListWithID id: String) throws {}
}

#Preview("Export actions") {
    let session = HouseholdPreviewData.session()
    Form {
        GroceryExportActions(
            controller: GroceryExportController(remindersStore: PreviewRemindersStore()),
            model: .preview(session: session, list: PlanPreviewData.groceryList, checked: ["garlic"]))
    }
    .dsReadableForm()
}

/// What the share sheet shows for a grocery list.
nonisolated enum GroceryShareText {
    /// The app's icon (`ShareIcon`, as Plus invites use), in the share sheet's header.
    static let previewImageName = "ShareIcon"
}
