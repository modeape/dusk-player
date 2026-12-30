import Foundation

/// Search by name inside one library. The names are read from the server once,
/// kept on the device and searched there. The server is only asked which of
/// the matches pass the filters, and for the rows on screen in full.
@MainActor
@Observable
final class LibraryNameSearchViewModel: LibraryFiltering {
    private let media: MediaService
    private let store: LibraryNameStore
    let library: Library

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            limit = Self.rowPageSize
            findMatches()
        }
    }

    private(set) var sort = defaultSort
    private(set) var filterState = LibraryFilterState()
    private(set) var availableFilterFields: [LibraryFilterField] = []

    /// The matches that pass the filters, sorted.
    private(set) var results: [LibraryName] = []
    private(set) var folders: [LibraryNameFolder] = []
    /// The server hasn't said for every match yet whether it passes.
    private(set) var isFiltering = false
    private(set) var filterError: String?
    /// Counts up when the matches or the filters change.
    private(set) var searchID = 0

    /// The rows' items by id, as they arrive.
    private(set) var items: [String: MediaItem] = [:]
    /// How many names the library has, once the server said so.
    private(set) var totalCount: Int?
    private(set) var error: String?

    private var index = LibraryNameIndex()
    /// Every match of the query, sorted, before the filters.
    private var matches: [LibraryName] = []
    /// What the server said about each id under `filterState`.
    @ObservationIgnored private var passes: [String: Bool] = [:]
    /// When every name was last read; nil while some are still missing.
    private var readAt: Date?
    private var limit = rowPageSize
    /// Not tied to the page: opening a result must not stop the first read.
    @ObservationIgnored private(set) var reading: Task<Void, Never>?

    /// Newest first, the names' own order.
    static let defaultSort = LibrarySortOption(.addedAt)
    /// What can be sorted without asking the server.
    static let sortFields: [LibrarySortField] = [.addedAt, .title, .duration]

    private static let rowPageSize = 50
    /// Newest names checked against the kept ones.
    private static let recentSize = 500
    private static let namePageSize = 3000
    private static let filterBatchSize = 1000
    /// Renamed videos only show up in a full read.
    private static let maximumAge: TimeInterval = 24 * 60 * 60

    init(library: Library, media: MediaService, store: LibraryNameStore = LibraryNameStore()) {
        self.library = library
        self.media = media
        self.store = store
    }

    var nameCount: Int { index.names.count }
    var hasAllNames: Bool { readAt != nil }

    /// The results listed so far.
    var rows: ArraySlice<LibraryName> { results.prefix(limit) }

    func showMoreRows() {
        if limit < results.count { limit += Self.rowPageSize }
    }

    // MARK: Matches

    private func findMatches() {
        folders = index.matchingFolders(query)
        matches = Self.sorted(index.matches(query), by: sort)
        searchID += 1
        updateResults()
    }

    func selectSort(_ sort: LibrarySortOption) {
        guard sort != self.sort else { return }
        self.sort = sort
        limit = Self.rowPageSize
        findMatches()
    }

    /// `names` come newest first. Ties stay so, unknown lengths go last.
    private static func sorted(_ names: [LibraryName], by sort: LibrarySortOption) -> [LibraryName] {
        func ordered(_ names: [LibraryName], _ isBefore: (LibraryName, LibraryName) -> Bool) -> [LibraryName] {
            names.enumerated().sorted { lhs, rhs in
                if isBefore(lhs.element, rhs.element) { return true }
                return !isBefore(rhs.element, lhs.element) && lhs.offset < rhs.offset
            }.map(\.element)
        }
        switch sort.field {
        case .title:
            let first: ComparisonResult = sort.isDescending ? .orderedDescending : .orderedAscending
            return ordered(names) { $0.title.localizedStandardCompare($1.title) == first }
        case .duration:
            return ordered(names) { lhs, rhs in
                guard let left = lhs.duration else { return false }
                guard let right = rhs.duration else { return true }
                return sort.isDescending ? left > right : left < right
            }
        default:
            return sort.isDescending ? names : names.reversed()
        }
    }

    // MARK: Filters

    var watchStatusOptions: [LibraryWatchStatus] {
        LibraryWatchStatus.options(for: library.libraryType)
    }

    func filterValues(for field: LibraryFilterField) async -> [LibraryFilterChoice] {
        (try? await media.libraryFilterChoices(for: field, in: library)) ?? []
    }

    /// Only for this search: the library page keeps its own.
    func applyFilters(_ state: LibraryFilterState) {
        guard state != filterState else { return }
        filterState = state
        passes = [:]
        limit = Self.rowPageSize
        searchID += 1
        updateResults()
    }

    private func updateResults() {
        filterError = nil
        guard !filterState.isEmpty else {
            results = matches
            isFiltering = false
            return
        }
        results = matches.filter { passes[$0.id] == true }
        isFiltering = matches.contains { passes[$0.id] == nil }
    }

    /// Asks the server about the matches it hasn't judged yet, or about all
    /// of them again after something was watched.
    func filterMatches(refreshing: Bool = false) async {
        guard !filterState.isEmpty else { return }
        let state = filterState
        let ids = matches.map(\.id).filter { refreshing || passes[$0] == nil }
        for start in stride(from: 0, to: ids.count, by: Self.filterBatchSize) {
            let batch = Array(ids[start..<min(start + Self.filterBatchSize, ids.count)])
            do {
                let passing = try await media.libraryItemIDs(batch, in: library, passing: state.libraryFilter)
                guard !Task.isCancelled, state == filterState else { return }
                for id in batch {
                    passes[id] = passing.contains(id)
                }
                updateResults()
            } catch {
                guard !Task.isCancelled, state == filterState else { return }
                filterError = error.localizedDescription
                return
            }
        }
    }

    // MARK: Names

    /// Takes the kept names, then brings them up to date with the server.
    func load() {
        guard reading == nil else { return }
        error = nil
        reading = Task {
            async let fields = try? media.libraryFilterFields(
                in: library, includesCollection: library.libraryType != .video
            )
            do {
                try await readNames()
            } catch {
                self.error = error.localizedDescription
            }
            if let fields = await fields { availableFilterFields = fields }
            reading = nil
        }
    }

    private func readNames() async throws {
        if readAt == nil {
            let store = store, libraryID = library.id
            let kept = await Task.detached {
                store.load(libraryID: libraryID).map { ($0.readAt, LibraryNameIndex($0.names)) }
            }.value
            if let kept { show(kept.1, readAt: kept.0) }
        }

        if let readAt, Date.now.timeIntervalSince(readAt) < Self.maximumAge {
            let recent = try await media.libraryNamePage(in: library, start: 0, size: Self.recentSize)
            totalCount = recent.totalSize
            let added = recent.names.filter { !index.contains($0) }
            // The count tells whether that was all: it is off after a
            // deletion, or when more were added than one page shows.
            if index.names.count + added.count == recent.totalSize {
                guard !added.isEmpty else { return }
                show(await Self.index(LibraryNameIndex(added), adding: index.names), readAt: readAt)
                await save()
                return
            }
        }

        let isFirstRead = readAt == nil
        var fresh = LibraryNameIndex()
        var page: LibraryNamePage
        var start = 0
        repeat {
            page = try await media.libraryNamePage(in: library, start: start, size: Self.namePageSize)
            totalCount = page.totalSize
            fresh = await Self.index(fresh, adding: page.names)
            // Searchable from the first page on.
            if isFirstRead { show(fresh, readAt: nil) }
            start = page.nextStart
        } while page.hasMore
        show(fresh, readAt: .now)
        await save()
    }

    /// Off the main actor: folding thousands of names takes a moment.
    private static func index(_ index: LibraryNameIndex, adding names: [LibraryName]) async -> LibraryNameIndex {
        await Task.detached {
            var index = index
            index.append(names)
            return index
        }.value
    }

    private func show(_ index: LibraryNameIndex, readAt: Date?) {
        self.index = index
        self.readAt = readAt
        findMatches()
    }

    private func save() async {
        guard let readAt else { return }
        let store = store, libraryID = library.id
        let saved = LibraryNameStore.Saved(readAt: readAt, names: index.names)
        await Task.detached { store.save(saved, libraryID: libraryID) }.value
    }

    // MARK: Rows

    /// Fetches the listed rows' items: the missing ones, or all of them for
    /// fresh progress and watched marks.
    func loadItems(refreshing: Bool = false) async {
        let ids = rows.map(\.id).filter { refreshing || items[$0] == nil }
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            guard let found = try? await media.libraryItems(in: library, ids: batch), !Task.isCancelled else { return }
            for item in found {
                items[item.itemID] = item
            }
        }
    }

    /// Back from a video: its progress and watched mark, and whether it still
    /// passes the filters.
    func refresh() async {
        await loadItems(refreshing: true)
        await filterMatches(refreshing: true)
    }

    func setWatched(_ watched: Bool, for item: MediaItem) async {
        try? await media.setWatchedAcrossServers(
            watched,
            id: MediaItemID(serverID: item.serverID ?? library.serverID, itemID: item.itemID)
        )
        await refresh()
    }
}
