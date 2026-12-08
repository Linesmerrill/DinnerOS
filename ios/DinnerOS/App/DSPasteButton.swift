import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system Paste button, drawn like `.dsPrimary`: the accent fill with the OnAccent label
/// (white on the light mode green, near-black on dark mode's lighter green, 4.5:1 or better).
/// It's still iOS's own paste control, so it reads the clipboard without asking to allow pasting.
///
/// SwiftUI's PasteButton can't set its label color: in dark mode it drew white on a green that
/// read 3.0:1 (Hark's build 136 review, item 2). UIPasteControl takes both colors.
struct DSPasteButton: UIViewRepresentable {
    enum Display {
        case title
        case iconAndTitle
    }

    var display: Display = .iconAndTitle
    var accessibilityIdentifier: String?
    /// The pasted text: a copied link comes as its text.
    let onPaste: ([String]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPaste: onPaste) }

    func makeUIView(context: Context) -> UIPasteControl {
        let control = UIPasteControl(configuration: Self.configuration(display))
        control.target = context.coordinator
        control.accessibilityIdentifier = accessibilityIdentifier
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        return control
    }

    func updateUIView(_ control: UIPasteControl, context: Context) {
        context.coordinator.onPaste = onPaste
        control.accessibilityIdentifier = accessibilityIdentifier
    }

    /// The shared primary look: a capsule in the accent color with the OnAccent label.
    static func configuration(_ display: Display) -> UIPasteControl.Configuration {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = display == .title ? .labelOnly : .iconAndLabel
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = UIColor(named: "AccentColor") ?? UIColor(DS.Colors.accent)
        configuration.baseForegroundColor = UIColor(DS.Colors.onAccent)
        return configuration
    }

    /// What the paste control pastes into: takes text and links, and hands on the text.
    final class Coordinator: UIResponder {
        var onPaste: ([String]) -> Void

        init(onPaste: @escaping ([String]) -> Void) {
            self.onPaste = onPaste
            super.init()
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: Self.acceptedTypes)
        }

        static let acceptedTypes = [UTType.plainText.identifier, UTType.text.identifier, UTType.url.identifier]

        override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool { !itemProviders.isEmpty }

        override func paste(itemProviders: [NSItemProvider]) {
            guard let provider = itemProviders.first else { return }
            let deliver: @Sendable (String?) -> Void = { [weak self] text in
                guard let text, !text.isEmpty else { return }
                Task { @MainActor in self?.onPaste([text]) }
            }
            if provider.canLoadObject(ofClass: String.self) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in deliver(text) }
            } else if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in deliver(url?.absoluteString) }
            }
        }
    }
}
