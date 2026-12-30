import Foundation

/// Libraries, browse, details and children. Each method is a route to the
/// server's `CatalogProviding` facet (docs/jellyfin/04-architecture.md §9,
/// `PlexCatalog`); the hidden-library filter, merging and the next/previous
/// episode walk stay here.
///
/// Every endpoint here takes a `serverID`. It is optional and defaults to nil
/// ("the primary server") so call sites that have not been routed yet keep
/// working, but anything that starts from a model — an item, a library, a
/// collection — must pass that model's own `serverID`, or the request lands on
/// a different server's rating keys.
extension MediaService {
    /// The catalog facet of one server's provider.
    func catalog(on serverID: String) -> any CatalogProviding {
        serverProvider(for: serverID).catalog
    }

    func getLibraries(serverID: String? = nil) async throws -> [Library] {
        try await catalog(on: resolveServerID(serverID)).libraries()
    }

    // MARK: - Library listings

    /// One page of a library in a neutral sort and filter.
    func libraryItems(
        in library: Library,
        start: Int = 0,
        size: Int = 50,
        sort: LibrarySortOption?,
        filter: LibraryFilter = LibraryFilter()
    ) async throws -> [MediaItem] {
        try await catalog(on: resolveServerID(library.serverID)).items(
            libraryID: library.key,
            kind: library.libraryType,
            start: start,
            size: size,
            sort: sort,
            filter: filter
        )
    }

    /// The A–Z table of a title-sorted listing under `filter`. Cheap even on
    /// a big library; it backs the grid's A–Z jump.
    func libraryLetterCounts(in library: Library, filter: LibraryFilter) async throws -> [LibraryLetterCount] {
        try await catalog(on: resolveServerID(library.serverID))
            .letterCounts(libraryID: library.key, kind: library.libraryType, filter: filter)
    }

    /// The sorts the library's menu offers.
    func librarySortFields(for library: Library) -> [LibrarySortField] {
        guard let serverID = try? resolveServerID(library.serverID) else {
            return LibrarySortField.fields(for: library.libraryType)
        }
        return catalog(on: serverID).sortFields(for: library.libraryType)
    }

    /// Whether the library can be browsed by its folders on the server.
    func offersFolders(in library: Library) -> Bool {
        guard let serverID = try? resolveServerID(library.serverID) else { return false }
        return catalog(on: serverID).offersFolders(for: library.libraryType)
    }

    /// One page of a library folder (the root when `folder` is nil).
    func libraryFolderPage(in library: Library, folder: LibraryFolder?, start: Int, size: Int) async throws -> LibraryFolderPage {
        try await catalog(on: resolveServerID(library.serverID))
            .folderPage(libraryID: library.key, folderID: folder?.id, start: start, size: size)
    }

    /// Every page of a library folder.
    func allLibraryFolderPages(in library: Library, folder: LibraryFolder?) async throws -> [LibraryFolderPage] {
        var pages = [try await libraryFolderPage(in: library, folder: folder, start: 0, size: 1000)]
        while let last = pages.last, last.hasMore {
            try Task.checkCancellation()
            pages.append(try await libraryFolderPage(in: library, folder: folder, start: last.nextStart, size: 1000))
        }
        return pages
    }

    /// The library folder holding a title's file, or nil when it lies in the
    /// library's root or the server doesn't tell its path. The server doesn't
    /// name an item's folder, so this follows the file's path down the tree.
    func libraryFolder(containing id: MediaItemID) async throws -> (library: Library, folder: LibraryFolder)? {
        let details = try await getMediaDetails(itemID: id.itemID, serverID: id.serverID)
        guard let file = details.media.first?.parts.first?.file,
              let library = try await getLibraries(serverID: id.serverID).first(where: { $0.key == details.libraryID })
        else { return nil }
        // Windows servers separate with backslashes.
        let path = file.split(separator: file.contains("/") ? "/" : "\\").dropLast().map(String.init)

        // The tree starts somewhere below the disk's root, so any directory
        // of the path can be its first level.
        let roots = try await subfolders(of: nil, in: library)
        for start in path.indices {
            guard var folder = roots[path[start]] else { continue }
            var isComplete = true
            for name in path[(start + 1)...] {
                guard let next = try await subfolders(of: folder, in: library)[name] else {
                    isComplete = false
                    break
                }
                folder = next
            }
            if isComplete { return (library, folder) }
        }
        return nil
    }

    private func subfolders(of folder: LibraryFolder?, in library: Library) async throws -> [String: LibraryFolder] {
        let folders = try await allLibraryFolderPages(in: library, folder: folder)
            .flatMap(\.entries)
            .compactMap { entry -> LibraryFolder? in
                if case .folder(let folder) = entry { return folder }
                return nil
            }
        return Dictionary(folders.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Name search

    /// Whether the library's names can be searched on the device.
    func offersNameSearch(in library: Library) -> Bool {
        (try? nameProvider(for: library)) != nil && offersFolders(in: library)
    }

    /// One page of the library's names, most recently added first.
    func libraryNamePage(in library: Library, start: Int, size: Int) async throws -> LibraryNamePage {
        try await nameProvider(for: library).names(libraryID: library.key, start: start, size: size)
    }

    /// The library's items with these ids, in any order.
    func libraryItems(in library: Library, ids: [String]) async throws -> [MediaItem] {
        try await nameProvider(for: library).items(libraryID: library.key, ids: ids)
    }

    /// Which of the library's items with these ids pass `filter`.
    func libraryItemIDs(_ ids: [String], in library: Library, passing filter: LibraryFilter) async throws -> Set<String> {
        try await nameProvider(for: library)
            .ids(ids, passing: filter, libraryID: library.key, kind: library.libraryType)
    }

    private func nameProvider(for library: Library) throws -> any LibraryNameProviding {
        guard let provider = catalog(on: try resolveServerID(library.serverID)) as? any LibraryNameProviding else {
            throw MediaServiceError.noServerConnected
        }
        return provider
    }

    /// The Filters sheet's fields for the library.
    func libraryFilterFields(in library: Library, includesCollection: Bool) async throws -> [LibraryFilterField] {
        try await catalog(on: resolveServerID(library.serverID))
            .filterFields(libraryID: library.key, includesCollection: includesCollection)
    }

    /// How many titles the library lists.
    func libraryItemCount(in library: Library) async throws -> Int {
        try await catalog(on: resolveServerID(library.serverID))
            .itemCount(libraryID: library.key, kind: library.libraryType, filter: LibraryFilter())
    }

    /// The genres a library's genre menu offers.
    func libraryGenreChoices(sectionId: String, serverID: String? = nil) async throws -> [LibraryFilterChoice] {
        try await catalog(on: resolveServerID(serverID)).genreChoices(libraryID: sectionId)
    }

    /// The values a Filters sheet field offers.
    func libraryFilterChoices(for field: LibraryFilterField, in library: Library) async throws -> [LibraryFilterChoice] {
        try await catalog(on: resolveServerID(library.serverID)).filterChoices(for: field)
    }

    /// A video library's channels. Each returned `key` plugs into
    /// `getLibraryItems(sectionId:filters: ["collection": key])` or
    /// `LibraryFilter.collectionID`.
    func getLibraryCollections(sectionId: String, serverID: String? = nil) async throws -> [MediaCollection] {
        try await catalog(on: resolveServerID(serverID)).channelCollections(libraryID: sectionId)
    }

    // MARK: - Children

    func getSeasons(showKey: String, serverID: String? = nil) async throws -> [Season] {
        try await catalog(on: resolveServerID(serverID)).seasons(showID: showKey)
    }

    func getEpisodes(seasonKey: String, serverID: String? = nil) async throws -> [Episode] {
        try await catalog(on: resolveServerID(serverID)).episodes(seasonID: seasonKey)
    }

    /// Every episode of a show, across all its seasons, in one request.
    func getAllEpisodes(showKey: String, serverID: String? = nil) async throws -> [Episode] {
        try await catalog(on: resolveServerID(serverID)).allEpisodes(showID: showKey)
    }

    /// Walks forward from an episode to the next one. Everything it reads comes
    /// from the same server the episode came from — an episode's siblings and
    /// its show's later seasons only exist there.
    func getNextEpisode(after episode: MediaDetails) async throws -> Episode? {
        guard episode.type == .episode,
              let seasonKey = episode.parentID,
              let showKey = episode.grandparentID else {
            return nil
        }

        let serverID = episode.serverID
        let currentSeasonEpisodes = try await getEpisodes(seasonKey: seasonKey, serverID: serverID)
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }

        if let currentEpisodeIndex = currentSeasonEpisodes.firstIndex(where: { $0.itemID == episode.itemID }),
           currentEpisodeIndex < currentSeasonEpisodes.index(before: currentSeasonEpisodes.endIndex) {
            return currentSeasonEpisodes[currentSeasonEpisodes.index(after: currentEpisodeIndex)]
        }

        if let currentEpisodeNumber = episode.index,
           let nextEpisodeInSeason = currentSeasonEpisodes.first(where: { ($0.index ?? 0) > currentEpisodeNumber }) {
            return nextEpisodeInSeason
        }

        let seasons = try await getSeasons(showKey: showKey, serverID: serverID)
            .sorted { $0.index < $1.index }

        let currentSeasonIndex = episode.parentIndex
            ?? seasons.first(where: { $0.itemID == seasonKey })?.index

        guard let currentSeasonIndex else { return nil }

        for season in seasons where season.index > currentSeasonIndex {
            let episodes = try await getEpisodes(seasonKey: season.itemID, serverID: serverID)
                .sorted { ($0.index ?? 0) < ($1.index ?? 0) }

            if let firstEpisode = episodes.first {
                return firstEpisode
            }
        }

        return nil
    }

    /// Both neighbours of an episode, for the player's Previous / Next Episode
    /// controls. Same server and ordering rules as `getNextEpisode`, but the
    /// current season is fetched once for both directions, and the show's
    /// seasons only when a neighbour lies outside it. Previous never steps from
    /// a regular season back into Specials (season 0).
    func getAdjacentEpisodes(around episode: MediaDetails) async throws -> AdjacentEpisodes {
        guard episode.type == .episode,
              let seasonKey = episode.parentID,
              let showKey = episode.grandparentID else {
            return AdjacentEpisodes()
        }

        let serverID = episode.serverID
        let currentSeasonEpisodes = try await getEpisodes(seasonKey: seasonKey, serverID: serverID)
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        var adjacent = AdjacentEpisodes.inSeason(currentSeasonEpisodes, around: episode)
        guard adjacent.previous == nil || adjacent.next == nil else { return adjacent }

        let seasons = try await getSeasons(showKey: showKey, serverID: serverID)
            .sorted { $0.index < $1.index }
        let currentSeasonIndex = episode.parentIndex
            ?? seasons.first(where: { $0.itemID == seasonKey })?.index
        guard let currentSeasonIndex else { return adjacent }

        if adjacent.next == nil {
            for season in seasons where season.index > currentSeasonIndex {
                let episodes = try await getEpisodes(seasonKey: season.itemID, serverID: serverID)
                if let first = episodes.min(by: { ($0.index ?? 0) < ($1.index ?? 0) }) {
                    adjacent.next = first
                    break
                }
            }
        }

        if adjacent.previous == nil {
            for season in seasons.reversed() where season.index < currentSeasonIndex && season.index > 0 {
                let episodes = try await getEpisodes(seasonKey: season.itemID, serverID: serverID)
                if let last = episodes.max(by: { ($0.index ?? 0) < ($1.index ?? 0) }) {
                    adjacent.previous = last
                    break
                }
            }
        }

        return adjacent
    }

    /// Hidden libraries' titles never come back, nor those of libraries the
    /// server excludes from global search: search feeds both the Search screen
    /// and Siri.
    func search(query: String, serverID: String? = nil) async throws -> [SearchSection] {
        let groups = try await catalog(on: resolveServerID(serverID)).searchGroups(query: query)

        return await loadedHiddenLibraryFilter(for: .search).filtering(groups)
            .filter { !$0.items.isEmpty }
            .flatMap { SearchSection.results(from: $0) }
    }

    /// - Parameter checkFiles: when `true`, asks the server to check the
    ///   backing files first, so a stale/missing version isn't chosen for
    ///   direct play. Used right before playback.
    func getMediaDetails(
        itemID: String,
        checkFiles: Bool = false,
        serverID: String? = nil
    ) async throws -> MediaDetails {
        try await catalog(on: resolveServerID(serverID)).details(itemID: itemID, checkFiles: checkFiles)
    }

}
