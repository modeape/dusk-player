import Foundation

/// Reads the section itself, so a library that is kept out of the server's
/// global search still answers.
extension PlexCatalog: LibraryNameProviding {
    /// `/library/sections/{id}/all` without the fields a name list has no use
    /// for: about 80 bytes a title on the wire.
    func names(libraryID: String, start: Int, size: Int) async throws -> LibraryNamePage {
        guard let transport else { throw MediaServiceError.noServerConnected }
        let data = try await transport.rawServerRequest(
            method: "GET",
            path: "/library/sections/\(libraryID)/all",
            queryItems: [
                URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
                URLQueryItem(name: "sort", value: "addedAt:desc"),
                URLQueryItem(name: "excludeElements", value: "Media,Genre,Country,Role,Director,Writer,Collection,Guid"),
                URLQueryItem(name: "excludeFields", value: "summary,tagline,art,thumb,guid,key,file"),
            ],
            timeoutInterval: nil,
            serverID: serverID
        )
        let container = try transport.decodeJSON(MetadataResponse<PlexNameDTO>.self, from: data, serverID: serverID)
            .MediaContainer
        let names = (container.Metadata ?? []).map { LibraryName(id: $0.ratingKey, title: $0.title) }
        return LibraryNamePage(names: names, start: start, totalSize: container.totalSize ?? start + names.count)
    }

    func items(libraryID: String, ids: [String]) async throws -> [MediaItem] {
        guard !ids.isEmpty else { return [] }
        return try await rawItems(
            libraryID: libraryID, start: 0, size: ids.count, sort: nil,
            filters: ["id": ids.joined(separator: ",")]
        )
    }
}

private struct PlexNameDTO: Decodable {
    let ratingKey: String
    let title: String
}
