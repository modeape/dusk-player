import Foundation

/// A folder of the library that holds videos itself.
struct LibraryNameFolder: Identifiable, Sendable {
    /// `LibraryName.folder`.
    let id: String
    let name: String
    /// One of its videos, which "Go to Folder" finds the folder by.
    let videoID: String
    fileprivate(set) var videoCount: Int
    fileprivate let bytes: [UInt8]
}

/// The names of one library, held for search as you type. A word is found
/// anywhere in a name and in any order; the server's own title filter only
/// finds the starts of words, in the order typed.
struct LibraryNameIndex: Sendable {
    private(set) var names: [LibraryName] = []
    private(set) var folders: [LibraryNameFolder] = []
    /// Each name as `folded(_:)`, for a plain byte search.
    private var bytes: [[UInt8]] = []
    /// Where each name's folder is in `folders`.
    private var folderIndexes: [Int?] = []
    private var folderIndexByID: [String: Int] = [:]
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
            folderIndexes.append(name.folder.map { count($0, videoID: name.id) })
        }
    }

    private mutating func count(_ folder: String, videoID: String) -> Int {
        if let index = folderIndexByID[folder] {
            folders[index].videoCount += 1
            return index
        }
        let name = LibraryName.folderName(folder)
        folders.append(LibraryNameFolder(
            id: folder, name: name, videoID: videoID, videoCount: 1,
            bytes: Array(Self.folded(name).utf8)
        ))
        folderIndexByID[folder] = folders.count - 1
        return folders.count - 1
    }

    /// The names that hold every typed word, in the index's order; none for a
    /// blank query. Words can also be the folder's, but not all of them: a
    /// folder's name alone finds the folder, not everything in it.
    func matches(_ query: String) -> [LibraryName] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        let wordsInFolder = folders.map { folder in words.map { Self.contains(folder.bytes, $0) } }
        return names.indices.filter { index in
            let inFolder = folderIndexes[index].map { wordsInFolder[$0] }
            var isInTitle = false
            for (word, text) in words.enumerated() {
                if Self.contains(bytes[index], text) {
                    isInTitle = true
                } else if inFolder?[word] != true {
                    return false
                }
            }
            return isInTitle
        }.map { names[$0] }
    }

    /// The folders whose name holds every typed word, by name.
    func matchingFolders(_ query: String) -> [LibraryNameFolder] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        return folders
            .filter { folder in words.allSatisfy { Self.contains(folder.bytes, $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func words(_ query: String) -> [[UInt8]] {
        folded(query).split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
    }

    /// Case and accents don't count, nor do apostrophes: the iPhone keyboard
    /// types a curly one.
    private static func folded(_ text: String) -> String {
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
        /// Raised when `LibraryName` gains something older files lack.
        static let currentFormat = 2

        var format = currentFormat
        /// When all names were last read from the server.
        let readAt: Date
        let names: [LibraryName]
    }

    var directory = URL.cachesDirectory.appending(path: "LibraryNames", directoryHint: .isDirectory)

    func load(libraryID: String) -> Saved? {
        guard let data = try? Data(contentsOf: file(libraryID)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.format == Saved.currentFormat else { return nil }
        return saved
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
