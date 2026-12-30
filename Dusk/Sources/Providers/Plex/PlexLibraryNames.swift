import Foundation

/// Reads the section itself, so a library that is kept out of the server's
/// global search still answers.
extension PlexCatalog: LibraryNameProviding {
    /// `/library/sections/{id}/all` without the fields a name list has no use
    /// for: about 100 bytes a title on the wire.
    func names(libraryID: String, start: Int, size: Int) async throws -> LibraryNamePage {
        let roots = try await rootFolders(libraryID: libraryID)
        let container: MetadataResponse<PlexNameDTO>.Container = try await slimListing(
            libraryID: libraryID, start: start, size: size,
            queryItems: [URLQueryItem(name: "sort", value: "addedAt:desc")]
        )
        let names = (container.Metadata ?? []).map { row in
            LibraryName(
                id: row.ratingKey, title: row.title, duration: row.duration,
                folder: row.Media?.first?.Part?.first?.file.flatMap { Self.folder(of: $0, below: roots) }
            )
        }
        return LibraryNamePage(names: names, start: start, totalSize: container.totalSize ?? start + names.count)
    }

    func items(libraryID: String, ids: [String]) async throws -> [MediaItem] {
        guard !ids.isEmpty else { return [] }
        return try await rawItems(
            libraryID: libraryID, start: 0, size: ids.count, sort: nil,
            filters: ["id": ids.joined(separator: ",")]
        )
    }

    /// The section's filters combine with a list of ids.
    func ids(_ ids: [String], passing filter: LibraryFilter, libraryID: String, kind: LibraryKind?) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        var filters = Self.queryFilters(filter, kind: kind)
        filters["id"] = ids.joined(separator: ",")
        let container: MetadataResponse<PlexIDDTO>.Container = try await slimListing(
            libraryID: libraryID, start: 0, size: ids.count, queryItems: Self.sortedQueryItems(filters)
        )
        return Set((container.Metadata ?? []).map(\.ratingKey))
    }

    private func slimListing<Row: Decodable>(
        libraryID: String, start: Int, size: Int, queryItems: [URLQueryItem]
    ) async throws -> MetadataResponse<Row>.Container {
        guard let transport else { throw MediaServiceError.noServerConnected }
        let data = try await transport.rawServerRequest(
            method: "GET",
            path: "/library/sections/\(libraryID)/all",
            queryItems: [
                URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
            ] + queryItems + [
                URLQueryItem(name: "excludeElements", value: "Stream,Genre,Country,Role,Director,Writer,Collection,Guid"),
                URLQueryItem(name: "excludeFields", value: Self.fieldsNamesDoWithout),
            ],
            timeoutInterval: nil,
            serverID: serverID
        )
        return try transport.decodeJSON(MetadataResponse<Row>.self, from: data, serverID: serverID).MediaContainer
    }

    private nonisolated static let fieldsNamesDoWithout = [
        "summary", "tagline", "art", "thumb", "guid", "key", "updatedAt", "originallyAvailableAt",
        "createdAtAccuracy", "createdAtTZOffset", "loudnessAnalysisVersion", "mediaCount", "mediaCountOptimized",
        "bitrate", "width", "height", "aspectRatio", "audioChannels", "audioCodec", "audioProfile", "videoCodec",
        "videoProfile", "videoResolution", "videoFrameRate", "container", "size", "has64bitOffsets",
        "optimizedForStreaming",
    ].joined(separator: ",")

    /// The directories the library is made of.
    private func rootFolders(libraryID: String) async throws -> [String] {
        guard let transport else { throw MediaServiceError.noServerConnected }
        let data = try await transport.rawServerRequest(
            method: "GET", path: "/library/sections", queryItems: nil, timeoutInterval: nil, serverID: serverID
        )
        let sections = try transport.decodeJSON(DirectoryResponse<PlexSectionFoldersDTO>.self, from: data, serverID: serverID)
            .MediaContainer.Directory ?? []
        return sections.first { $0.key == libraryID }?.Location?.map(\.path) ?? []
    }

    /// Joined by slashes, also for a Windows server's paths.
    nonisolated static func folder(of file: String, below roots: [String]) -> String? {
        let separator: Character = file.contains("/") ? "/" : "\\"
        func parts(_ path: String) -> [Substring] { path.split(separator: separator) }
        let directories = parts(file).dropLast()
        let root = roots.map(parts)
            .filter { directories.starts(with: $0) }
            .max { $0.count < $1.count }
        guard let root else { return nil }
        return directories.dropFirst(root.count).joined(separator: "/").nilIfEmpty
    }
}

private struct PlexNameDTO: Decodable {
    let ratingKey: String
    let title: String
    let duration: Int?
    let Media: [Version]?

    struct Version: Decodable { let Part: [File]? }
    struct File: Decodable { let file: String? }
}

private struct PlexIDDTO: Decodable {
    let ratingKey: String
}

private struct PlexSectionFoldersDTO: Decodable {
    let key: String
    let Location: [Folder]?

    struct Folder: Decodable { let path: String }
}
