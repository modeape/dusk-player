import Foundation

/// The little of a title that search on the device needs.
struct LibraryName: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    /// In milliseconds.
    var duration: Int?
    /// The path of the file's folder below the library's root.
    var folder: String?

    /// The folder as shown: without the root's own subfolder, which most of a
    /// library can share, unless the file lies right in it.
    var folderName: String? {
        folder.map(Self.folderName)
    }

    static func folderName(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return (parts.count > 1 ? parts.dropFirst() : parts[...]).joined(separator: " / ")
    }
}

/// One page of a library's names, newest first.
struct LibraryNamePage: Sendable {
    let names: [LibraryName]
    let start: Int
    let totalSize: Int

    var nextStart: Int { start + names.count }
    var hasMore: Bool { !names.isEmpty && nextStart < totalSize }
}
