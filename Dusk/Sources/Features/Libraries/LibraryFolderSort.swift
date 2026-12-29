import Foundation

/// Sorting inside a folder. Servers return a folder in one fixed order and
/// ignore `sort`, so the app sorts the rows itself.
enum LibraryFolderSort {
    static let fields: [LibrarySortField] = [.addedAt, .title, .duration]

    /// Subfolders stay on top: they carry only a title, so just a title sort
    /// reorders them. Files the server gives no value for go last.
    static func sorted(_ entries: [LibraryFolderEntry], by sort: LibrarySortOption) -> [LibraryFolderEntry] {
        var folders: [LibraryFolder] = []
        var items: [MediaItem] = []
        for entry in entries {
            switch entry {
            case .folder(let folder): folders.append(folder)
            case .item(let item): items.append(item)
            }
        }
        if sort.field == .title {
            folders = ordered(folders, descending: sort.isDescending) { $0.title.localizedStandardCompare($1.title) }
        }
        items = switch sort.field {
        case .addedAt: ordered(items, by: \.addedAt, descending: sort.isDescending)
        case .duration: ordered(items, by: \.duration, descending: sort.isDescending)
        default: ordered(items, descending: sort.isDescending) { $0.title.localizedStandardCompare($1.title) }
        }
        return folders.map { .folder($0) } + items.map { .item($0) }
    }

    private static func ordered(_ items: [MediaItem], by value: (MediaItem) -> Int?, descending: Bool) -> [MediaItem] {
        let known = items.filter { value($0) != nil }
        let unknown = items.filter { value($0) == nil }
        return ordered(known, descending: descending) { lhs, rhs in
            let (left, right) = (value(lhs) ?? 0, value(rhs) ?? 0)
            return left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
        } + unknown
    }

    /// Ties keep the server's order.
    private static func ordered<Row>(
        _ rows: [Row], descending: Bool, compare: (Row, Row) -> ComparisonResult
    ) -> [Row] {
        rows.enumerated().sorted { lhs, rhs in
            switch compare(lhs.element, rhs.element) {
            case .orderedSame: lhs.offset < rhs.offset
            case .orderedAscending: !descending
            case .orderedDescending: descending
            }
        }.map(\.element)
    }
}

/// The sort picked in any folder, used for all of them. None is the server's
/// own order.
struct LibraryFolderSortStore {
    static let key = "libraryFolderSort"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var sort: LibrarySortOption? {
        defaults.string(forKey: Self.key)
            .flatMap(LibrarySortOption.init(rawValue:))
            .flatMap { LibraryFolderSort.fields.contains($0.field) ? $0 : nil }
    }

    func setSort(_ sort: LibrarySortOption?) {
        defaults.set(sort?.rawValue, forKey: Self.key)
    }
}
