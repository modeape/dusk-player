#if os(iOS)
import SwiftUI

/// Opens name search for one library, also one the server keeps out of its
/// global search.
struct LibraryNameSearchToolbarLink: View {
    let library: Library

    var body: some View {
        NavigationLink(value: AppNavigationRoute.libraryNameSearch(library)) {
            Image(systemName: "magnifyingglass")
        }
        .tint(Color.primary)
        .accessibilityLabel("Search \(library.title)")
    }
}

struct LibraryNameSearchView: View {
    @Environment(PlaybackCoordinator.self) private var playback
    @State private var viewModel: LibraryNameSearchViewModel
    @State private var isSearchPresented = false
    @State private var hasAppeared = false

    init(library: Library, media: MediaService) {
        _viewModel = State(initialValue: LibraryNameSearchViewModel(library: library, media: media))
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()
            content
        }
        .duskNavigationTitle(viewModel.library.title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $viewModel.query,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search names"
        )
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .onAppear {
            viewModel.load()
            if hasAppeared {
                refreshRows()
            } else {
                hasAppeared = true
                // Opened to type: start with the field active, once the push
                // has settled (as `SearchRootContent`).
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    isSearchPresented = true
                }
            }
        }
        // Waits for a pause in the typing.
        .task(id: viewModel.rows.map(\.id)) {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            await viewModel.loadItems()
        }
        .onChange(of: playback.showPlayer) { _, isShowing in
            if !isShowing { refreshRows() }
        }
    }

    private func refreshRows() {
        Task { await viewModel.loadItems(refreshing: true) }
    }

    @ViewBuilder
    private var content: some View {
        if !viewModel.matches.isEmpty {
            results
        } else if let error = viewModel.error, !viewModel.hasAllNames {
            FeatureErrorView(message: error) { viewModel.load() }
        } else if viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty {
            FeatureEmptyStateView(
                systemImage: "magnifyingglass",
                title: "Search \(viewModel.library.title)",
                message: viewModel.hasAllNames ? "\(viewModel.nameCount.formatted()) names" : progress
            )
        } else if viewModel.hasAllNames {
            FeatureEmptyStateView(
                systemImage: "film.stack",
                title: "No Results",
                message: "No name in \(viewModel.library.title) matches \u{201C}\(viewModel.query)\u{201D}."
            )
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text(progress).foregroundStyle(.secondary)
            }
        }
    }

    /// Only until the library's names have been read for the first time.
    private var progress: String {
        guard let total = viewModel.totalCount else { return "Reading names\u{2026}" }
        return "Reading names: \(viewModel.nameCount.formatted()) of \(total.formatted())"
    }

    private var results: some View {
        List {
            Text(viewModel.hasAllNames ? summary : "\(summary) \u{00B7} \(progress)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .rowLayout()
                .listRowSeparator(.hidden)

            ForEach(viewModel.rows) { name in
                row(name)
                    .rowLayout()
                    .onAppear {
                        if name.id == viewModel.rows.last?.id { viewModel.showMoreRows() }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
    }

    private var summary: String {
        let count = viewModel.matches.count
        return count == 1 ? "1 result" : "\(count.formatted()) results"
    }

    /// The name shows at once; picture, details and link follow.
    @ViewBuilder
    private func row(_ name: LibraryName) -> some View {
        if let item = viewModel.items[name.id] {
            NavigationLink(value: AppNavigationRoute.destination(for: item)) {
                LibraryFolderRowLabel(entry: .item(item), besideFiles: true)
            }
            .contextMenu {
                MediaItemContextMenuContent(
                    item: item,
                    onMarkWatched: { Task { await viewModel.setWatched(true, for: item) } },
                    onMarkUnwatched: { Task { await viewModel.setWatched(false, for: item) } }
                )
            }
        } else {
            HStack(spacing: LibraryFolderRowMetrics.spacing) {
                RoundedRectangle(cornerRadius: LibraryFolderRowMetrics.cornerRadius, style: .continuous)
                    .fill(Color.duskSurface)
                    .frame(width: LibraryFolderRowMetrics.thumbWidth, height: LibraryFolderRowMetrics.thumbHeight)
                Text(name.title)
                    .font(DuskFont.rowTitle(ios: .body))
                    .foregroundStyle(Color.duskTextPrimary)
                    .lineLimit(2)
            }
        }
    }
}

private extension View {
    /// The folder list's row margins.
    func rowLayout() -> some View {
        listRowInsets(EdgeInsets(
            top: 8, leading: LibraryFolderRowMetrics.margin,
            bottom: 8, trailing: LibraryFolderRowMetrics.margin
        ))
        .listRowBackground(Color.duskBackground)
    }
}
#endif
