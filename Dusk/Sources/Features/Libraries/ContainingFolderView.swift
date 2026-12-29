import SwiftUI

/// "Go to Folder": finds the folder a video's file is in, then shows it.
struct ContainingFolderView: View {
    let id: MediaItemID
    let media: MediaService

    @State private var place: (library: Library, folder: LibraryFolder)?
    @State private var error: String?

    var body: some View {
        if let place {
            LibraryFolderView(library: place.library, folder: place.folder, media: media)
        } else {
            ZStack {
                Color.duskBackground.ignoresSafeArea()
                if let error {
                    FeatureErrorView(message: error) {
                        Task { await find() }
                    }
                } else {
                    FeatureLoadingView()
                }
            }
            .task { await find() }
        }
    }

    private func find() async {
        error = nil
        do {
            place = try await media.libraryFolder(containing: id)
            if place == nil { error = "This video isn\u{2019}t in a folder of its library." }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
