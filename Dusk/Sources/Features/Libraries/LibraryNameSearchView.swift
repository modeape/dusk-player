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
    @State private var showsFilters = false
    @State private var showsAllFolders = false

    init(library: Library, media: MediaService) {
        _viewModel = State(initialValue: LibraryNameSearchViewModel(library: library, media: media))
    }

    var body: some View {
        ZStack {
            Color.duskBackground.ignoresSafeArea()
            VStack(spacing: 0) {
                controls
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $showsFilters) {
            LibraryFiltersSheet(viewModel: viewModel) { showsFilters = false }
        }
        .duskNavigationTitle(viewModel.library.title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $viewModel.query,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Video or folder name"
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
        .onChange(of: viewModel.query) { showsAllFolders = false }
        // Both wait for a pause in the typing.
        .task(id: viewModel.searchID) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await viewModel.filterMatches()
        }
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
        Task { await viewModel.refresh() }
    }

    // MARK: Filters and sort

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                let isUnwatched = viewModel.filterState.watchStatus == .unwatched
                chip("Unwatched", systemImage: isUnwatched ? "checkmark.circle.fill" : "circle", isOn: isUnwatched) {
                    var state = viewModel.filterState
                    state.watchStatus = isUnwatched ? .all : .unwatched
                    viewModel.applyFilters(state)
                }

                let count = viewModel.filterState.activeCount
                chip(count > 0 ? "Filters \u{00B7} \(count)" : "Filters", systemImage: "slider.horizontal.3", isOn: count > 0) {
                    showsFilters = true
                }

                Menu {
                    LibrarySortMenuSections(
                        fields: LibraryNameSearchViewModel.sortFields, selected: viewModel.sort
                    ) { sort in
                        if let sort { viewModel.selectSort(sort) }
                    }
                } label: {
                    BrowseChipMenuLabel(
                        value: viewModel.sort.title,
                        systemImage: "arrow.up.arrow.down.circle",
                        isActive: viewModel.sort != LibraryNameSearchViewModel.defaultSort,
                        accessibilityTitle: "Sort"
                    )
                }
            }
            .padding(.horizontal, LibraryFolderRowMetrics.margin)
            .padding(.vertical, 8)
        }
    }

    /// The library page's filter chip.
    private func chip(
        _ title: String, systemImage: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(DuskFont.glyphMedium(ios: .headline))
                    .foregroundStyle(isOn ? Color.duskBackground : Color.duskTextSecondary)
                Text(title)
                    .font(DuskFont.buttonLabel(ios: .subheadline.weight(.medium)).monospacedDigit())
                    .foregroundStyle(isOn ? Color.duskBackground : Color.duskTextPrimary)
                    .lineLimit(1)
            }
            .browseChipPill(
                cornerRadius: 18,
                fill: isOn ? Color.duskTextPrimary : Color.duskSurface,
                stroke: isOn ? Color.clear : Color.duskTextSecondary.opacity(0.18)
            )
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Results

    @ViewBuilder
    private var content: some View {
        if !viewModel.results.isEmpty || !viewModel.folders.isEmpty {
            results
        } else if let error = viewModel.error, !viewModel.hasAllNames {
            FeatureErrorView(message: error) { viewModel.load() }
        } else if viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty {
            FeatureEmptyStateView(
                systemImage: "magnifyingglass",
                title: "Search \(viewModel.library.title)",
                message: viewModel.hasAllNames ? "\(viewModel.nameCount.formatted()) names" : progress
            )
        } else if let error = viewModel.filterError {
            FeatureErrorView(message: error) {
                Task { await viewModel.filterMatches() }
            }
        } else if viewModel.isFiltering {
            FeatureLoadingView()
        } else if viewModel.hasAllNames {
            FeatureEmptyStateView(
                systemImage: "film.stack",
                title: "No Results",
                message: viewModel.filterState.isEmpty
                    ? "No name in \(viewModel.library.title) matches \u{201C}\(viewModel.query)\u{201D}."
                    : "No name matches \u{201C}\(viewModel.query)\u{201D} with these filters."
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
            if !viewModel.folders.isEmpty {
                folders
            }

            HStack(spacing: 8) {
                Text(summary)
                    .monospacedDigit()
                if viewModel.isFiltering, viewModel.filterError == nil {
                    ProgressView()
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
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
        let count = viewModel.results.count
        var parts = [count == 1 ? "1 video" : "\(count.formatted()) videos"]
        if let error = viewModel.filterError { parts.append(error) }
        if !viewModel.hasAllNames { parts.append(progress) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private static let folderCount = 5

    @ViewBuilder
    private var folders: some View {
        ForEach(showsAllFolders ? viewModel.folders[...] : viewModel.folders.prefix(Self.folderCount)) { folder in
            NavigationLink(value: AppNavigationRoute.containingFolder(
                of: MediaItemID(serverID: viewModel.library.serverID, itemID: folder.videoID)
            )) {
                HStack(spacing: LibraryFolderRowMetrics.glyphSpacing) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(folder.name)
                        .foregroundStyle(Color.duskTextPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(folder.videoCount.formatted())
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .rowLayout()
        }

        if viewModel.folders.count > Self.folderCount, !showsAllFolders {
            Button("Show All \(viewModel.folders.count.formatted()) Folders") { showsAllFolders = true }
                .font(.subheadline.weight(.medium))
                .rowLayout()
        }
    }

    /// Name, length and folder show at once; picture and link follow.
    @ViewBuilder
    private func row(_ name: LibraryName) -> some View {
        if let item = viewModel.items[name.id] {
            NavigationLink(value: AppNavigationRoute.destination(for: item)) {
                LibraryNameRowLabel(name: name, item: item)
            }
            .contextMenu {
                MediaItemContextMenuContent(
                    item: item,
                    onMarkWatched: { Task { await viewModel.setWatched(true, for: item) } },
                    onMarkUnwatched: { Task { await viewModel.setWatched(false, for: item) } }
                )
            }
        } else {
            LibraryNameRowLabel(name: name, item: nil)
        }
    }
}

/// A result: still, name, length with the date, and the folder it is in.
private struct LibraryNameRowLabel: View {
    @Environment(MediaService.self) private var media

    let name: LibraryName
    let item: MediaItem?

    var body: some View {
        HStack(spacing: LibraryFolderRowMetrics.spacing) {
            let width = Int(LibraryFolderRowMetrics.thumbWidth)
            let height = Int(LibraryFolderRowMetrics.thumbHeight)
            PosterArtwork(
                imageURL: item?.landscapeImageURL(media: media, width: width, height: height),
                fallbackImageURL: item?.posterImageURL(media: media, width: width, height: height),
                progress: item?.posterProgress,
                width: LibraryFolderRowMetrics.thumbWidth,
                imageAspectRatio: 16.0 / 9.0,
                cornerRadius: LibraryFolderRowMetrics.cornerRadius
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(name.title)
                    .font(DuskFont.rowTitle(ios: .body))
                    .foregroundStyle(Color.duskTextPrimary)
                    .lineLimit(2)

                if let details {
                    Text(details)
                        .font(DuskFont.metadata(ios: .subheadline))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let folder = name.folderName {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                        Text(folder)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(DuskFont.metadata(ios: .subheadline))
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if item?.posterIsWatched == true {
                Image(systemName: "checkmark")
                    .font(DuskFont.glyphSmall(ios: .footnote.weight(.semibold)))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Watched")
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var details: String? {
        [
            name.duration.flatMap(Self.length),
            item.flatMap {
                MediaTextFormatter.clipCardSubtitle(
                    originallyAvailableAt: $0.originallyAvailableAt, duration: nil, fallbackYear: $0.year
                )
            },
        ]
        .compactMap { $0 }
        .joined(separator: " \u{00B7} ")
        .nilIfEmpty
    }

    /// `4:05` or `1:04:05`.
    private static func length(milliseconds: Int) -> String? {
        guard milliseconds > 0 else { return nil }
        let length = Duration.milliseconds(milliseconds)
        return length.formatted(.time(pattern: milliseconds < 3_600_000 ? .minuteSecond : .hourMinuteSecond))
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
