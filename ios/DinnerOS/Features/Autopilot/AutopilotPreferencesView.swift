import SwiftUI

/// Every Autopilot preference, one screen per section, with who changed it last and a
/// change history. Reachable from the Household tab and the Week tab's menu.
struct AutopilotPreferencesView: View {
    @Environment(AutopilotStore.self) private var autopilot
    @Environment(HouseholdStore.self) private var households
    /// Optional so previews needn't supply one.
    @Environment(AutopilotDeviceContext.self) private var deviceContext: AutopilotDeviceContext?

    @State private var isOnboarding = false

    private var canEdit: Bool {
        households.access?.can(.planEdit) == true
    }

    var body: some View {
        content
            .navigationTitle("Autopilot Preferences")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: households.current?.household.id) {
                guard let householdID = households.current?.household.id else { return }
                await autopilot.activate(householdID: householdID)
            }
            .dsSheet(isPresented: $isOnboarding) {
                AutopilotOnboardingView()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch autopilot.phase {
        case .idle, .loading:
            ProgressView("Loading preferences…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t Load Preferences", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await autopilot.reloadProfile() }
                }
                .buttonStyle(.dsPrimary(.small))
            }
        case .loaded:
            if let profile = autopilot.profile {
                list(profile)
            }
        }
    }

    private func list(_ profile: AutopilotProfile) -> some View {
        List {
            if let refreshError = autopilot.refreshError {
                Section {
                    FormErrorLabel(message: refreshError)
                }
            }
            if !profile.configured {
                Section {
                    VStack(alignment: .leading, spacing: DS.Space.sm) {
                        Label("Autopilot Isn’t Set Up Yet", systemImage: "sparkles")
                            .font(.headline)
                        Text("Until it is, Autopilot uses the usual settings below.")
                            .foregroundStyle(DS.Colors.secondaryText)
                        if canEdit {
                            Button("Set Up Autopilot") { isOnboarding = true }
                                .buttonStyle(.dsPrimary(.small))
                        }
                    }
                    .padding(.vertical, DS.Space.xxs)
                }
            }
            // Setup's three questions first, then everything it no longer asks — which is
            // where the cook-time mix, equipment, weekday rules, and pairings now live.
            Section {
                ForEach(AutopilotSection.allCases.filter(\.isInSetup)) { section in
                    row(section, profile: profile)
                }
            } header: {
                DSSectionHeader {
                    Text("From Setup")
                }
            }
            Section {
                ForEach(AutopilotSection.allCases.filter { !$0.isInSetup }) { section in
                    row(section, profile: profile)
                }
            } header: {
                DSSectionHeader {
                    Text("Fine-Tune Autopilot")
                }
            } footer: {
                DSSectionFooter {
                    Text(
                        "Setup doesn’t ask about these. Autopilot uses the usual settings until you change them, and each change shows who made it."
                    )
                }
            }
            // Per device and per member, so it shows whatever the member's role.
            if let deviceContext {
                AutopilotDeviceContextSection(context: deviceContext)
            }
            Section {
                NavigationLink {
                    AutopilotLearningView()
                } label: {
                    Label("What Autopilot Learned", systemImage: "lightbulb")
                }
                NavigationLink {
                    AutopilotHistoryView()
                } label: {
                    Label("Change History", systemImage: "clock.arrow.circlepath")
                }
            }
            if profile.configured, canEdit {
                Section {
                    Button("Run Setup Again", systemImage: "wand.and.stars") { isOnboarding = true }
                } footer: {
                    DSSectionFooter {
                        Text("Asks the three setup questions again, starting from your current answers.")
                    }
                }
            }
        }
        .refreshable { await autopilot.reloadProfile() }
    }

    private func row(_ section: AutopilotSection, profile: AutopilotProfile) -> some View {
        NavigationLink {
            // Pairing rules are a list of rules, not one form, so they have their own screen.
            if section == .pairings {
                PairingRulesView()
            } else {
                AutopilotSectionEditor(section: section)
            }
        } label: {
            SectionRow(section: section, profile: profile, vocabulary: autopilot.vocabulary)
        }
    }
}

private struct SectionRow: View {
    let section: AutopilotSection
    let profile: AutopilotProfile
    let vocabulary: AutopilotVocabulary?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: DS.Space.hairline) {
                Text(section.title)
                Text(section.detail)
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                Text(AutopilotFormat.sectionSummary(section, settings: profile.settings, vocabulary: vocabulary))
                    .font(.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .lineLimit(2)
                SectionAttributionText(change: profile.sections[section])
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }
        } icon: {
            Image(systemName: section.systemImage)
                .foregroundStyle(.tint)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Edits one section and saves it whole with `PATCH`.
struct AutopilotSectionEditor: View {
    let section: AutopilotSection

    @Environment(AutopilotStore.self) private var autopilot
    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss

    @State private var settings: AutopilotSettings?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var canEdit: Bool {
        households.access?.can(.planEdit) == true
    }

    private var changedSections: Set<AutopilotSection> {
        guard let settings, let original = autopilot.profile?.settings else { return [] }
        return settings.sectionsDiffering(from: original)
    }

    var body: some View {
        Form {
            if let vocabulary = autopilot.vocabulary, let binding = Binding($settings) {
                AutopilotSectionForm(
                    section: section, settings: binding, vocabulary: vocabulary,
                    householdServings: households.current?.household.defaultServings)
            }
            Section {
                if let errorMessage {
                    FormErrorLabel(message: errorMessage)
                }
            } footer: {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    SectionAttributionText(change: autopilot.profile?.sections[section])
                    if !canEdit {
                        Text("Your role can see Autopilot preferences but not change them.")
                    }
                }
            }
        }
        .dsReadableForm()
        .disabled(!canEdit || isSaving)
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canEdit {
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(!changedSections.contains(section))
                    }
                }
            }
        }
        // The bar's Save scrolls out of reach on the Duo's cover screen (build 124).
        .dsCoverScreenConfirm(
            "Save", isBusy: isSaving, isEnabled: changedSections.contains(section), isShown: canEdit,
            identifier: CoverScreenConfirmID.save
        ) { save() }
        .onAppear {
            if settings == nil {
                settings = autopilot.profile?.settings
            }
        }
    }

    private func save() {
        guard let settings else { return }
        if let message = settings.validationMessage {
            errorMessage = message
            return
        }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await autopilot.saveSections([section], from: settings)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = HouseholdStore.message(for: error)
            }
        }
    }
}

/// Preference, week context, and recipe override changes, newest first.
struct AutopilotHistoryView: View {
    @Environment(AutopilotStore.self) private var autopilot
    @Environment(HouseholdStore.self) private var households
    @Environment(AuthSession.self) private var session
    @Environment(RecipeLibrary.self) private var library

    @State private var items: [AutopilotHistoryItem]?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let items {
                if items.isEmpty {
                    ContentUnavailableView(
                        "No Changes Yet", systemImage: "clock",
                        description: Text("Changes to preferences, week plans, and recipe settings appear here."))
                } else {
                    List(Array(items.enumerated()), id: \.offset) { _, item in
                        row(item)
                    }
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn’t Load History", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") {
                        Task { await load() }
                    }
                    .buttonStyle(.dsPrimary(.small))
                }
            } else {
                ProgressView("Loading history…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Change History")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ item: AutopilotHistoryItem) -> some View {
        let recipeName = item.recipeID.flatMap { id in
            library.cachedRecipe(id: id)?.name ?? library.items.first { $0.id == id }?.name
        }
        let who = AutopilotFormat.memberName(
            item.userID, members: households.current?.members, currentUserID: session.currentUser?.id)
        return VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(
                AutopilotFormat.historyTitle(
                    item, vocabulary: autopilot.vocabulary, recipeName: recipeName,
                    weekStartsOn: households.weekStartsOn)
            )
            .font(.headline)
            ForEach(AutopilotFormat.historyLines(item, vocabulary: autopilot.vocabulary), id: \.self) { line in
                Text(line)
                    .font(.subheadline)
            }
            Text("\(who) · \(item.occurredAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
        }
        .padding(.vertical, DS.Space.hairline)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        do {
            items = try await autopilot.history()
            loadError = nil
        } catch is CancellationError {
            return
        } catch {
            loadError = HouseholdStore.message(for: error)
        }
    }
}

#Preview {
    let session = HouseholdPreviewData.session()
    NavigationStack {
        AutopilotPreferencesView()
    }
    .environment(session)
    .environment(HouseholdPreviewData.store(session: session))
    .environment(RecipePreviewData.library(session: session))
    .environment(AutopilotPreviewData.store(session: session))
}
