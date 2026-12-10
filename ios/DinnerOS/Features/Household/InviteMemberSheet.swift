import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Invites someone by email, then shows the one-time invite code to share.
struct InviteMemberSheet: View {
    /// Roles the current user may grant. The server re-checks the chosen role.
    let roles: [HouseholdRole]
    let householdName: String

    @Environment(HouseholdStore.self) private var households
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var role: HouseholdRole
    @State private var isSending = false
    @State private var errorMessage: String?
    @State private var result: CreateInvitationResponse?
    @FocusState private var isEmailFocused: Bool

    init(roles: [HouseholdRole], householdName: String) {
        self.roles = roles
        self.householdName = householdName
        _role = State(initialValue: roles.contains(.member) ? .member : roles.first ?? .member)
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    InviteCreatedView(result: result, householdName: householdName)
                } else {
                    form
                }
            }
            // Short so it never truncates; the footer names the household (build 121).
            .navigationTitle(result == nil ? "Add Someone" : "Join Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if result == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isSending {
                            ProgressView()
                        } else {
                            Button("Send") {
                                Task { await send() }
                            }
                            .disabled(trimmedEmail.isEmpty || roles.isEmpty)
                        }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        // Swiping away the code screen by accident would lose a code shown only once.
        .interactiveDismissDisabled(isSending || result != nil)
    }

    private var form: some View {
        Form {
            Section {
                TextField("Email Address", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($isEmailFocused)
                    .onSubmit { Task { await send() } }
                    .onAppear { isEmailFocused = true }
            } footer: {
                DSSectionFooter {
                    Text(
                        "They’ll get an email with a link and a code to join \(householdName). Invitations expire after 7 days."
                    )
                }
            }
            if roles.isEmpty {
                Section {
                    Text("Your role can’t invite people to this household.")
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            } else {
                Section {
                    Picker("Role", selection: $role) {
                        ForEach(roles) { role in
                            Text(role.displayName).tag(role)
                        }
                    }
                } footer: {
                    DSSectionFooter {
                        Text(role.summary)
                    }
                }
            }
            if let errorMessage {
                Section {
                    FormErrorLabel(message: errorMessage)
                }
            }
        }
        .disabled(isSending)
        .dsReadableForm()
    }

    private func send() async {
        guard !trimmedEmail.isEmpty, !roles.isEmpty, !isSending else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        do {
            result = try await households.createInvitation(email: trimmedEmail, role: role)
        } catch is CancellationError {
            // The sheet went away.
        } catch {
            errorMessage = HouseholdStore.message(for: error)
        }
    }
}

/// The one-time invite code, with copy and share.
struct InviteCreatedView: View {
    let result: CreateInvitationResponse
    let householdName: String

    @Environment(\.appConfiguration) private var configuration
    @State private var didCopy = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: DS.Space.s) {
                    Image(systemName: result.emailDelivered ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(DS.Typography.largeTitle)
                        .foregroundStyle(result.emailDelivered ? DS.Colors.success : DS.Colors.warning)
                        .accessibilityHidden(true)
                    Text(result.emailDelivered ? "Invitation Sent" : "Email Not Sent")
                        .font(DS.Typography.title)
                    Text(
                        result.emailDelivered
                            ? "We emailed \(result.invitation.email) a link to join."
                            : "We couldn’t email \(result.invitation.email). The invitation still works: share the code below."
                    )
                    .font(DS.Typography.subheadline)
                    .foregroundStyle(DS.Colors.secondaryText)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
            }
            Section {
                Text(result.code)
                    .font(DS.Typography.largeTitle.monospaced())
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .textSelection(.enabled)
                    .speechSpellsOutCharacters()
                Button {
                    copyCode()
                } label: {
                    DSIconRow(systemImage: didCopy ? "checkmark" : "doc.on.doc") {
                        Text(didCopy ? "Copied" : "Copy Code")
                    }
                }
                ShareLink(item: shareMessage) {
                    DSIconRow(systemImage: "square.and.arrow.up") { Text("Share Join Code") }
                }
            } header: {
                DSSectionHeader {
                    Text("Join Code")
                }
            } footer: {
                DSSectionFooter {
                    Text(
                        "This code is shown only once. One person can use it within 7 days, so share it only with \(result.invitation.email)."
                    )
                }
            }
        }
        .dsReadableForm()
    }

    private var shareMessage: String {
        String(
            localized:
                "Join our household “\(householdName)” on \(configuration.displayName) so we share one meal plan and grocery list. In the app, choose Join with a Code and enter \(result.code)."
        )
    }

    private func copyCode() {
        // The code expires from the clipboard so it doesn't linger there.
        Clipboard.copy(result.code, expiresAfter: 10 * 60)
        didCopy = true
    }
}

#Preview("Form") {
    let session = HouseholdPreviewData.session()
    InviteMemberSheet(roles: HouseholdRole.assignable, householdName: "The Lovelace Kitchen")
        .environment(session)
        .environment(HouseholdPreviewData.store(session: session))
}

#Preview("Code, email failed") {
    NavigationStack {
        InviteCreatedView(
            result: CreateInvitationResponse(
                invitation: HouseholdPreviewData.invitations[0], code: "7K2QX-M9D4P", emailDelivered: false),
            householdName: "The Lovelace Kitchen")
    }
}
