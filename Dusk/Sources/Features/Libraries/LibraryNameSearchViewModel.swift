import Foundation

/// Search by name inside one library. The names are read from the server once,
/// kept on the device and searched there; only the rows on screen are asked
/// for in full.
@MainActor
@Observable
final class LibraryNameSearchViewModel {
    private let media: MediaService
    private let store: LibraryNameStore
    let library: Library

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            limit = Self.rowPageSize
            matches = index.matches(query)
        }
    }

    private(set) var matches: [LibraryName] = []
    /// The rows' items by id, as they arrive.
    private(set) var items: [String: MediaItem] = [:]
    /// How many names the library has, once the server said so.
    private(set) var totalCount: Int?
    private(set) var error: String?

    private var index = LibraryNameIndex()
    /// When every name was last read; nil while some are still missing.
    private var readAt: Date?
    private var limit = rowPageSize
    /// Not tied to the page: opening a result must not stop the first read.
    @ObservationIgnored private(set) var reading: Task<Void, Never>?

    private static let rowPageSize = 50
    /// Newest names checked against the kept ones.
    private static let recentSize = 500
    private static let namePageSize = 3000
    /// Renamed videos only show up in a full read.
    private static let maximumAge: TimeInterval = 24 * 60 * 60

    init(library: Library, media: MediaService, store: LibraryNameStore = LibraryNameStore()) {
        self.library = library
        self.media = media
        self.store = store
    }

    var nameCount: Int { index.names.count }
    var hasAllNames: Bool { readAt != nil }

    /// The matches listed so far.
    var rows: ArraySlice<LibraryName> { matches.prefix(limit) }

    func showMoreRows() {
        if limit < matches.count { limit += Self.rowPageSize }
    }

    // MARK: Names

    /// Takes the kept names, then brings them up to date with the server.
    func load() {
        guard reading == nil else { return }
        error = nil
        reading = Task {
            do {
                try await readNames()
            } catch {
                self.error = error.localizedDescription
            }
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
        matches = index.matches(query)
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

    func setWatched(_ watched: Bool, for item: MediaItem) async {
        try? await media.setWatchedAcrossServers(
            watched,
            id: MediaItemID(serverID: item.serverID ?? library.serverID, itemID: item.itemID)
        )
        await loadItems(refreshing: true)
    }
}
