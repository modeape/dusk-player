import Foundation

/// One folder of a library (the library's root when `folder` is nil): paged
/// subfolders and files in the server's fixed order, or all of them at once
/// in the picked sort.
@MainActor
@Observable
final class LibraryFolderViewModel {
    private let media: MediaService
    let library: Library
    let folder: LibraryFolder?

    private(set) var entries: [LibraryFolderEntry] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error: String?
    private(set) var hasMore = false
    private(set) var sort: LibrarySortOption?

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

    /// The folder's files are listed beside its subfolders, or alone.
    var hasFiles: Bool {
        entries.contains { $0.item != nil }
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
    }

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
            let pages = try await loadPages(firstSize: pageSize)
            guard current == generation else { return }
            show(pages)
        } catch {
            // Leaving the page cancels its load; coming back starts it again.
            guard current == generation, !Task.isCancelled else { return }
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
        guard let pages = try? await loadPages(firstSize: max(nextStart, pageSize)),
              current == generation else { return }
        show(pages)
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

    /// The first page, and for a sort every page after it: the order is only
    /// known once all rows are.
    private func loadPages(firstSize: Int) async throws -> [LibraryFolderPage] {
        guard sort != nil else {
            return [try await media.libraryFolderPage(in: library, folder: folder, start: 0, size: firstSize)]
        }
        return try await media.allLibraryFolderPages(in: library, folder: folder)
    }

    private func show(_ pages: [LibraryFolderPage]) {
        hasLoaded = true
        error = nil
        entries = []
        for page in pages {
            append(page)
        }
        if let sort {
            entries = LibraryFolderSort.sorted(entries, by: sort)
        }
    }

    private func append(_ page: LibraryFolderPage) {
        var listed = Set(entries.map(\.id))
        entries += page.entries.filter { listed.insert($0.id).inserted }
        nextStart = page.nextStart
        hasMore = page.hasMore
    }
}
