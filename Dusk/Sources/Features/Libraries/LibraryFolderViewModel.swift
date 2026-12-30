import Foundation

/// One folder of a library (the library's root when `folder` is nil): paged
/// subfolders and files in the server's fixed order, or all of them at once
/// when sorted or filtered.
@MainActor
@Observable
final class LibraryFolderViewModel: LibraryFiltering {
    private let media: MediaService
    let library: Library
    let folder: LibraryFolder?

    private(set) var entries: [LibraryFolderEntry] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error: String?
    private(set) var hasMore = false
    private(set) var sort: LibrarySortOption?
    /// The folder's files are listed beside its subfolders, or alone. Stays
    /// on when the filters leave none of them.
    private(set) var hasFiles = false
    /// Only for this page, so that no folder seems to miss videos later.
    private(set) var filterState = LibraryFilterState()
    private(set) var availableFilterFields: [LibraryFilterField] = []
    @ObservationIgnored private var hasLoadedFilterFields = false

    private let sortStore: LibraryFolderSortStore
    private let pageSize: Int
    /// Server offset of the next page. Counts rows the server sent, which can
    /// be more than `entries` holds.
    private var nextStart = 0
    private(set) var hasLoaded = false
    private var generation = 0

    init(library: Library, folder: LibraryFolder?, media: MediaService, pageSize: Int = 100,
         sortStore: LibraryFolderSortStore = LibraryFolderSortStore()) {
        self.library = library
        self.folder = folder
        self.media = media
        self.pageSize = pageSize
        self.sortStore = sortStore
        sort = sortStore.sort
    }

    var title: String { folder?.title ?? library.title }

    /// The server filters a library's titles, which a show library's files,
    /// its episodes, are not.
    var offersFilters: Bool {
        library.libraryType != .show && media.offersNameSearch(in: library)
    }

    /// The loaded files in the folder's order, episodes included.
    var playThrough: PlaybackListContext? {
        PlaybackListContext(title: title, plexItems: entries.compactMap(\.item), isFolder: true)
    }

    /// The first page, or fresh watch state for the rows already listed when
    /// the page comes back on screen.
    func load() async {
        // Another folder's menu may have changed the sort since.
        if sort != sortStore.sort {
            sort = sortStore.sort
            await reload()
        } else if hasLoaded {
            await refresh()
        } else {
            await reload()
        }
        await loadFilterFieldsIfNeeded()
    }

    // MARK: Filters

    var watchStatusOptions: [LibraryWatchStatus] {
        LibraryWatchStatus.options(for: library.libraryType)
    }

    func filterValues(for field: LibraryFilterField) async -> [LibraryFilterChoice] {
        (try? await media.libraryFilterChoices(for: field, in: library)) ?? []
    }

    func applyFilters(_ state: LibraryFilterState) async {
        guard state != filterState else { return }
        filterState = state
        await reload()
    }

    private func loadFilterFieldsIfNeeded() async {
        guard hasFiles, offersFilters, !hasLoadedFilterFields else { return }
        guard let fields = try? await media.libraryFilterFields(
            in: library, includesCollection: library.libraryType != .video
        ) else { return }
        hasLoadedFilterFields = true
        availableFilterFields = fields
    }

    // MARK: Listing

    /// Nil is the server's own order.
    func selectSort(_ sort: LibrarySortOption?) async {
        guard sort != self.sort else { return }
        self.sort = sort
        sortStore.setSort(sort)
        await reload()
    }

    func reload() async {
        generation += 1
        let current = generation
        isLoading = true
        isLoadingMore = false
        error = nil
        defer { if current == generation { isLoading = false } }
        do {
            let listing = try await loadListing(firstSize: pageSize)
            guard current == generation else { return }
            show(listing)
        } catch {
            // Leaving the page cancels its load; coming back starts it again.
            guard current == generation, !Task.isCancelled else { return }
            // Rows the filters may not let through must not stay.
            if !filterState.isEmpty { entries = [] }
            self.error = error.localizedDescription
        }
    }

    /// Reads the listed rows again in one request and swaps them in place, so
    /// neither the scroll position nor the focus moves. Keeps what is listed
    /// when the server does not answer.
    func refresh() async {
        guard hasLoaded, !isLoading else { return }
        generation += 1
        let current = generation
        isLoadingMore = false
        guard let listing = try? await loadListing(firstSize: max(nextStart, pageSize)),
              current == generation else { return }
        show(listing)
    }

    func loadMoreIfNeeded(currentEntry entry: LibraryFolderEntry) async {
        guard hasMore, !isLoadingMore, !isLoading,
              entries.suffix(pageSize / 2).contains(where: { $0.id == entry.id }) else { return }
        let current = generation
        isLoadingMore = true
        defer { if current == generation { isLoadingMore = false } }
        guard let page = try? await media.libraryFolderPage(
            in: library, folder: folder, start: nextStart, size: pageSize
        ), current == generation else { return }
        append(page)
    }

    func setWatched(_ watched: Bool, for item: MediaItem) async {
        try? await media.setWatchedAcrossServers(
            watched,
            id: MediaItemID(serverID: item.serverID ?? library.serverID, itemID: item.itemID)
        )
        // Also after a failed write: the row then shows what the server has.
        await refresh()
    }

    private struct Listing {
        let pages: [LibraryFolderPage]
        /// The files that pass the filters; nil without any.
        var passing: Set<String>?
    }

    /// The first page, and for a sort or filter every page after it: what
    /// comes first is only known once all rows are.
    private func loadListing(firstSize: Int) async throws -> Listing {
        guard sort != nil || !filterState.isEmpty else {
            return Listing(pages: [try await media.libraryFolderPage(in: library, folder: folder, start: 0, size: firstSize)])
        }
        let state = filterState
        let pages = try await media.allLibraryFolderPages(in: library, folder: folder)
        guard !state.isEmpty else { return Listing(pages: pages) }
        // The server can't filter a folder, but it can filter its files.
        var passing: Set<String> = []
        for page in pages {
            let ids = page.entries.compactMap(\.item?.itemID)
            guard !ids.isEmpty else { continue }
            passing.formUnion(try await media.libraryItemIDs(ids, in: library, passing: state.libraryFilter))
        }
        return Listing(pages: pages, passing: passing)
    }

    private func show(_ listing: Listing) {
        hasLoaded = true
        error = nil
        entries = []
        hasFiles = false
        for page in listing.pages {
            append(page)
        }
        if let passing = listing.passing {
            entries.removeAll { entry in entry.item.map { !passing.contains($0.itemID) } ?? false }
        }
        if let sort {
            entries = LibraryFolderSort.sorted(entries, by: sort)
        }
    }

    private func append(_ page: LibraryFolderPage) {
        var listed = Set(entries.map(\.id))
        entries += page.entries.filter { listed.insert($0.id).inserted }
        hasFiles = hasFiles || page.entries.contains { $0.item != nil }
        nextStart = page.nextStart
        hasMore = page.hasMore
    }
}
