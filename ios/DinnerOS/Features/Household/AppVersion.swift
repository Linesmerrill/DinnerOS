import SwiftUI
import UIKit

/// This copy of the app's version, build, iOS version and device, for the Household tab's last
/// line and for anything sent to us about a problem, so a report can be matched to a build.
nonisolated struct AppVersion: Equatable, Sendable {
    let version: String
    let build: String
    let systemVersion: String
    /// The hardware model, such as "iPhone17,1".
    let model: String

    init(version: String, build: String, systemVersion: String, model: String) {
        self.version = version
        self.build = build
        self.systemVersion = systemVersion
        self.model = model
    }

    init(infoDictionary info: [String: Any]?, systemVersion: String, model: String) {
        version = info?["CFBundleShortVersionString"] as? String ?? "?"
        build = info?["CFBundleVersion"] as? String ?? "?"
        self.systemVersion = systemVersion
        self.model = model
    }

    /// "1.1.0 (124)", the way TestFlight shows a build.
    var number: String { "\(version) (\(build))" }

    /// The Household tab's last line, and what tapping it copies: "Version 1.1.0 (124)".
    var line: String { String(localized: "Version \(number)") }

    /// What VoiceOver reads: "Version 1.1.0, build 124".
    var spoken: String { String(localized: "Version \(version), build \(build)") }

    /// The lines added to an email about a problem.
    var details: String {
        [
            line,
            String(localized: "iOS \(systemVersion)"),
            String(localized: "Device: \(model)"),
        ].joined(separator: "\n")
    }

    /// An email to us with the details already filled in under the space for the message.
    func emailURL(to address: String, subject: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: "\n\n\n" + details),
        ]
        return components.url
    }

    /// This app on this phone.
    @MainActor static var current: AppVersion {
        AppVersion(
            infoDictionary: Bundle.main.infoDictionary, systemVersion: UIDevice.current.systemVersion,
            model: hardwareModel())
    }

    /// The hardware model ("iPhone17,1"). A simulator reports the model it stands in for.
    static func hardwareModel(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty { return simulated }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return machine.isEmpty ? "Unknown" : machine
    }
}

/// The Household tab's last line, "Version 1.1.0 (124)", in every build. Tapping it copies the
/// line and shows the Copied HUD, so it can be pasted into a message (Merrill, Nov 30).
struct AppVersionLine: View {
    var version = AppVersion.current

    var body: some View {
        Button {
            Clipboard.copy(version.line)
        } label: {
            Text(version.line)
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(version.spoken)
        .accessibilityHint("Double-tap to copy.")
        .accessibilityIdentifier("household.version")
    }
}

/// "Join the Beta", with its line under it, when the server has a public TestFlight link. Opens
/// the link (TestFlight, or Safari when TestFlight isn't installed). Hidden in a TestFlight
/// build, which is the beta already, and until the build's channel is known.
struct JoinBetaLink: View {
    @Environment(AppSettingsStore.self) private var settings: AppSettingsStore?
    private let builds = BuildChannelStore.shared

    static func shows(channel: BuildChannel?, url: URL?) -> Bool {
        guard url != nil, let channel else { return false }
        return channel != .testFlight
    }

    var body: some View {
        if let url = settings?.betaURL, Self.shows(channel: builds.channel, url: url) {
            Link(destination: url) {
                DSIconRow(systemImage: "testtube.2") {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text("Join the Beta")
                        Text("Get new features first. Beta builds can have bugs.")
                            .font(DS.Typography.subheadline)
                            .foregroundStyle(DS.Colors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("household.joinBeta")
        }
    }
}
