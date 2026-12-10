import PhotosUI
import SwiftUI

/// Choose Photo: search Google Images for the dish, already filled in with the recipe's name, or
/// pick from the phone's library. Either way the photo is uploaded and kept with the recipe.
struct RecipePhotoChooser: View {
    let initialQuery: String
    let onPicked: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var place: Place = .web
    @State private var libraryItem: PhotosPickerItem?
    @State private var libraryError: String?

    enum Place: Hashable {
        case web
        case library
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Where", selection: $place) {
                    Text("Search the Web").tag(Place.web)
                    Text("Photo Library").tag(Place.library)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, DS.Space.s)
                switch place {
                case .web:
                    WebImageSearchView(initialQuery: initialQuery, onPicked: onPicked)
                case .library:
                    library
                }
            }
            .navigationTitle("Choose a Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var library: some View {
        VStack(spacing: 0) {
            if let libraryError {
                Label(libraryError, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                    .padding(DS.Space.s)
            }
            PhotosPicker(selection: $libraryItem, matching: .images, photoLibrary: .shared()) {
                Text("Photo Library")
            }
            .photosPickerStyle(.inline)
            .photosPickerDisabledCapabilities([.selectionActions])
            .photosPickerAccessoryVisibility(.hidden, edges: .all)
            .ignoresSafeArea(edges: .bottom)
        }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                libraryItem = nil
                if let data, let image = UIImage(data: data) {
                    onPicked(image)
                } else {
                    libraryError = String(localized: "Couldn’t open that photo. Try another one.")
                }
            }
        }
    }
}
