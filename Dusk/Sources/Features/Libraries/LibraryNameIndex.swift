import Foundation

/// The names of one library, held for search as you type. A name matches when
/// it holds every typed word, anywhere and in any order; the server's own
/// title filter only finds the starts of words, in the order typed.
struct LibraryNameIndex: Sendable {
    private(set) var names: [LibraryName] = []
    /// Each name as `folded(_:)`, for a plain byte search.
    private var bytes: [[UInt8]] = []
    private var ids: Set<String> = []

    init(_ names: [LibraryName] = []) {
        append(names)
    }

    func contains(_ name: LibraryName) -> Bool { ids.contains(name.id) }

    /// Adds the names it doesn't hold yet: a page can repeat a title when one
    /// was added to the library in between.
    mutating func append(_ added: [LibraryName]) {
        for name in added where ids.insert(name.id).inserted {
            names.append(name)
            bytes.append(Array(Self.folded(name.title).utf8))
        }
    }

    /// The matching names in the index's order; none for a blank query.
    func matches(_ query: String) -> [LibraryName] {
        let words = Self.folded(query).split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        guard !words.isEmpty else { return [] }
        return names.indices
            .filter { index in words.allSatisfy { Self.contains(bytes[index], $0) } }
            .map { names[$0] }
    }

    /// Case and accents don't count, nor do apostrophes: the iPhone keyboard
    /// types a curly one.
    static func folded(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { !"'\u{2018}\u{2019}`".contains($0) }
    }

    private static func contains(_ text: [UInt8], _ word: [UInt8]) -> Bool {
        guard text.count >= word.count else { return false }
        return text.withUnsafeBytes { text in
            word.withUnsafeBytes { word in
                guard let start = text.baseAddress, let wordStart = word.baseAddress else { return false }
                return memmem(start, text.count, wordStart, word.count) != nil
            }
        }
    }
}

/// Keeps a library's names on the device between launches. In Caches: the
/// system may clear it, and the names are then read again.
struct LibraryNameStore: Sendable {
    struct Saved: Codable, Sendable {
        /// When all names were last read from the server.
        let readAt: Date
        let names: [LibraryName]
    }

    var directory = URL.cachesDirectory.appending(path: "LibraryNames", directoryHint: .isDirectory)

    func load(libraryID: String) -> Saved? {
        guard let data = try? Data(contentsOf: file(libraryID)) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    func save(_ saved: Saved, libraryID: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: file(libraryID), options: .atomic)
    }

    private func file(_ libraryID: String) -> URL {
        let name = libraryID.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return directory.appending(path: String(name) + ".json", directoryHint: .notDirectory)
    }
}
