import Foundation

/// A catalog that can hand over all names of a library at once, for search on
/// the device. Catalogs without it offer no name search.
@MainActor
protocol LibraryNameProviding: Sendable {
    /// One page of the library's names, most recently added first.
    func names(libraryID: String, start: Int, size: Int) async throws -> LibraryNamePage

    /// The full items behind some of those names, in any order. Ids the
    /// library no longer has are left out.
    func items(libraryID: String, ids: [String]) async throws -> [MediaItem]

    /// Which of `ids` pass `filter`.
    func ids(_ ids: [String], passing filter: LibraryFilter, libraryID: String, kind: LibraryKind?) async throws -> Set<String>
}
