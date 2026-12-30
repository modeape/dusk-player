import Foundation

/// A title of a library with nothing but its name, for search on the device.
struct LibraryName: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let title: String
}

/// One page of a library's names, newest first.
struct LibraryNamePage: Sendable {
    let names: [LibraryName]
    let start: Int
    let totalSize: Int

    var nextStart: Int { start + names.count }
    var hasMore: Bool { !names.isEmpty && nextStart < totalSize }
}
