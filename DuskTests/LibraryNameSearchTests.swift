import Foundation
import Testing
@testable import Dusk

/// Search by name inside one library: matching on the device, and keeping the
/// names in step with the server.
@Suite("Library name search", .serialized)
@MainActor
struct LibraryNameSearchTests {
    // MARK: Matching

    private func found(_ query: String, in titles: [String]) -> [String] {
        LibraryNameIndex(titles.enumerated().map { LibraryName(id: String($0.offset), title: $0.element) })
            .matches(query).map(\.title)
    }

    @Test func findsWordsAnywhereInAnyOrder() {
        let titles = ["Beach Trip 2024", "trip_to_the-beach.part2", "Sandbeaches", "Mountain Trip"]
        #expect(found("beach", in: titles) == Array(titles[0...2]))
        #expect(found("trip beach", in: titles) == Array(titles[0...1]))
        #expect(found("  BEACH   trip ", in: titles) == Array(titles[0...1]))
        #expect(found("each", in: titles) == Array(titles[0...2]))
        #expect(found("2024", in: titles) == [titles[0]])
        #expect(found("the-beach.part", in: titles) == [titles[1]])
        #expect(found("beach nowhere", in: titles).isEmpty)
        #expect(found("", in: titles).isEmpty)
        #expect(found("  ", in: titles).isEmpty)
        #expect(found("'", in: titles).isEmpty)
    }

    @Test func ignoresAccentsAndApostrophes() {
        // The second one is decomposed, as Mac disks name files.
        let titles = ["Café Müller", "Cafe\u{301} Two", "Don't Stop", "日本の海"]
        #expect(found("cafe", in: titles) == Array(titles[0...1]))
        #expect(found("café", in: titles) == Array(titles[0...1]))
        #expect(found("don\u{2019}t", in: titles) == [titles[2]])
        #expect(found("dont", in: titles) == [titles[2]])
        #expect(found("の海", in: titles) == [titles[3]])
    }

    @Test func foldersAreFoundAndNarrow() {
        func name(_ id: String, _ title: String, in folder: String?) -> LibraryName {
            LibraryName(id: id, title: title, folder: folder)
        }
        let index = LibraryNameIndex([
            name("1", "Beach", in: "All/Jane Doe"), name("2", "Harbour", in: "All/Jane Doe"),
            name("3", "Beach", in: "All/John 10"), name("4", "Jane at sea", in: "All/John 2"),
            name("5", "Beach", in: "Loose"), name("6", "Beach", in: nil), name("7", "Beach", in: "All/Jane Doe/Day 1"),
        ])
        func videos(_ query: String) -> [String] { index.matches(query).map(\.id) }
        func folders(_ query: String) -> [String] { index.matchingFolders(query).map { "\($0.name) \($0.videoCount)" } }

        // A folder's name finds the folder; its videos need a word of their own.
        #expect(videos("jane") == ["4"])
        #expect(folders("jane") == ["Jane Doe 2", "Jane Doe / Day 1 1"])
        #expect(videos("beach jane") == ["1", "7"])
        #expect(videos("doe har") == ["2"])
        #expect(folders("john") == ["John 2 1", "John 10 1"])
        #expect(index.matchingFolders("john").map(\.videoID) == ["4", "3"])
        // The subfolder nearly everything is in isn't part of the name.
        #expect(videos("all beach").isEmpty)
        #expect(folders("all").isEmpty)
        #expect(folders("loose") == ["Loose 1"])
        #expect(folders("").isEmpty)
    }

    // MARK: Plex

    @Test func plexFoldersAreRelativeToTheLibrary() {
        func folder(_ file: String, _ roots: String...) -> String? { PlexCatalog.folder(of: file, below: roots) }
        #expect(folder("/media/disk/All/Trip/a.mp4", "/media/disk") == "All/Trip")
        #expect(folder("/media/disk/All/Trip/a.mp4", "/media/disk/", "/media/disk/All") == "Trip")
        #expect(folder("/media/disk/a.mp4", "/media/disk") == nil)
        #expect(folder("/media/disk2/All/a.mp4", "/media/disk") == nil)
        #expect(folder(#"H:\raw\All\Trip\a.mp4"#, #"H:\raw"#) == "All/Trip")
        #expect(folder("a.mp4", "/media/disk") == nil)
    }

    @Test func plexAsksTheLibraryItself() async throws {
        let transport = PlexSubtitleSearchRequestTests.RecordingTransport()
        let catalog = PlexCatalog(serverID: "machine", transport: transport)
        transport.response = Data(#"""
            {"MediaContainer":{"size":2,"totalSize":9,
              "Directory":[{"key":"1","Location":[{"path":"/tv"}]},{"key":"7","Location":[{"id":1,"path":"/media/disk"}]}],
              "Metadata":[
                {"ratingKey":"3","title":"C","duration":65000,"Media":[{"Part":[{"file":"/media/disk/All/Trip/c.mp4"}]}]},
                {"ratingKey":"2","title":"B"}]}}
            """#.utf8)
        let page = try await catalog.names(libraryID: "7", start: 4, size: 2)
        #expect(page.names == [
            LibraryName(id: "3", title: "C", duration: 65000, folder: "All/Trip"), LibraryName(id: "2", title: "B"),
        ])
        #expect(page.nextStart == 6)
        #expect(page.hasMore)

        transport.response = Data(#"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"3","key":"/library/metadata/3","type":"movie","subtype":"clip","title":"C"}]}}"#.utf8)
        let items = try await catalog.items(libraryID: "7", ids: ["3", "2"])
        #expect(items.map(\.id) == [MediaItemID(serverID: "machine", itemID: "3")])
        #expect(items.first?.isClip == true)

        #expect(transport.calls.map(\.path) == ["/library/sections", "/library/sections/7/all", "/library/sections/7/all"])
        #expect(transport.calls[1].query?.contains(URLQueryItem(name: "sort", value: "addedAt:desc")) == true)
        #expect(transport.calls.last?.query?.contains(URLQueryItem(name: "id", value: "3,2")) == true)
        _ = try await catalog.items(libraryID: "7", ids: [])
        #expect(transport.calls.count == 3)

        let passing = try await catalog.ids(
            ["3", "2"], passing: LibraryFilter(watchStatus: .unwatched, choices: ["year": "2024"]), libraryID: "7", kind: .video
        )
        #expect(passing == ["3"])
        for item in [("id", "3,2"), ("unwatched", "1"), ("year", "2024"), ("X-Plex-Container-Size", "2")] {
            #expect(transport.calls.last?.query?.contains(URLQueryItem(name: item.0, value: item.1)) == true)
        }
    }

    // MARK: View model

    private struct Setup {
        let fake: FakeMediaServerProvider
        let service: MediaService
        let library: Library
        let store: LibraryNameStore

        @MainActor func model() -> LibraryNameSearchViewModel {
            LibraryNameSearchViewModel(library: library, media: service, store: store)
        }

        @MainActor func loaded() async -> LibraryNameSearchViewModel {
            let model = model()
            await load(model)
            return model
        }

        @MainActor func load(_ model: LibraryNameSearchViewModel) async {
            model.load()
            await model.reading?.value
        }

        /// The name pages asked for since the last call.
        @MainActor func requests() -> [String] {
            let all = fake.calls.filter { $0.hasPrefix("names") }
            defer { fake.forgetCalls() }
            return all
        }

        @MainActor func tearDown() {
            ServerPool.forget(serverID: fake.descriptor.id)
            service.session.invalidateAndCancel()
            service.slowQuerySession.invalidateAndCancel()
            service.probeSession.invalidateAndCancel()
            service.bootstrapSession.invalidateAndCancel()
            try? FileManager.default.removeItem(at: store.directory)
        }
    }

    private func setUp(count: Int) -> Setup {
        let serverID = "fake-\(UUID().uuidString)"
        let fake = FakeMediaServerProvider(serverID: serverID)
        fake.libraryItems["lib"] = (0..<count).reversed().map { clip($0, on: serverID) }
        return Setup(
            fake: fake,
            service: MediaService(
                urlProtocolClasses: [FakeNetworkRecorder.self],
                serverRegistry: ServerRegistry(records: [
                    serverID: ServerRecord(kind: fake.descriptor.kind, accountID: nil, name: fake.descriptor.name),
                ]),
                additionalProviderFactories: [FakeProviderFactory(provider: fake)]
            ),
            library: Library(
                serverID: serverID, key: "lib", title: "Recordings", type: "movie", subtype: "clip",
                agent: nil, scanner: nil, language: nil, uuid: nil, updatedAt: nil, createdAt: nil,
                scannedAt: nil, thumb: nil, art: nil, composite: nil, visibility: .excludedFromHomeAndSearch
            ),
            store: LibraryNameStore(directory: FileManager.default.temporaryDirectory.appending(path: serverID))
        )
    }

    private func clip(
        _ number: Int, on serverID: String, title: String? = nil, duration: Int? = nil, playCount: Int? = nil
    ) -> MediaItem {
        FakeMedia.item(
            serverID: serverID, itemID: "\(number)", type: .clip, title: title ?? "Clip \(number)",
            duration: duration, playCount: playCount
        )
    }

    @Test func readsEveryNameOnceThenOnlyTheNewOnes() async throws {
        let setup = setUp(count: 3200)
        defer { setup.tearDown() }
        let serverID = setup.fake.descriptor.id

        // Typed before the names arrive: the results follow by themselves.
        let first = setup.model()
        first.query = "clip 31"
        #expect(first.results.isEmpty)
        #expect(!first.hasAllNames)
        await setup.load(first)
        #expect(first.hasAllNames)
        #expect(first.nameCount == 3200)
        #expect(first.results.first?.title == "Clip 3199")
        #expect(setup.requests() == ["names(0,3000)", "names(3000,3000)"])

        // The next visit takes the kept names and asks for recent ones only.
        let second = await setup.loaded()
        #expect(second.nameCount == 3200)
        #expect(setup.requests() == ["names(0,500)"])

        setup.fake.libraryItems["lib"]?.insert(clip(9000, on: serverID, title: "Brand New"), at: 0)
        await setup.load(second)
        second.query = "new"
        #expect(second.results.map(\.id) == ["9000"])
        #expect(setup.requests() == ["names(0,500)"])
        let third = await setup.loaded()
        #expect(third.nameCount == 3201)
        #expect(setup.requests() == ["names(0,500)"])

        // A deleted video: the count is off, so all names are read again.
        setup.fake.libraryItems["lib"]?.remove(at: 100)
        let fourth = await setup.loaded()
        #expect(fourth.nameCount == 3200)
        #expect(setup.requests() == ["names(0,500)", "names(0,3000)", "names(3000,3000)"])
    }

    @Test func rereadsNamesAfterADayAndWorksWithoutTheServer() async throws {
        let setup = setUp(count: 2)
        defer { setup.tearDown() }
        let kept = [LibraryName(id: "1", title: "Old Name"), LibraryName(id: "0", title: "Clip 0")]
        func keep(hoursAgo: Double) {
            setup.store.save(.init(readAt: .now - hoursAgo * 3600, names: kept), libraryID: setup.library.id)
        }

        keep(hoursAgo: 1)
        let recent = await setup.loaded()
        recent.query = "old"
        #expect(recent.results.map(\.id) == ["1"])

        keep(hoursAgo: 25)
        let stale = await setup.loaded()
        stale.query = "old"
        #expect(stale.results.isEmpty)
        stale.query = "clip"
        #expect(stale.results.map(\.id) == ["1", "0"])

        keep(hoursAgo: 25)
        setup.fake.namesError = FakeProviderError.notFound("server")
        let offline = await setup.loaded()
        offline.query = "old"
        #expect(offline.results.map(\.id) == ["1"])
        #expect(offline.error != nil)
        #expect(offline.hasAllNames)
    }

    @Test func fetchesOnlyTheListedRows() async throws {
        let setup = setUp(count: 180)
        defer { setup.tearDown() }
        let model = await setup.loaded()
        model.query = "clip"
        #expect(model.results.count == 180)
        #expect(model.rows.count == 50)
        await model.loadItems()
        #expect(model.items.count == 50)
        #expect(model.items["179"]?.title == "Clip 179")

        setup.fake.forgetCalls()
        await model.loadItems()
        #expect(setup.fake.calls.isEmpty)
        model.showMoreRows()
        await model.loadItems()
        #expect(model.items.count == 100)
        #expect(setup.fake.calls == ["itemsByID(50)"])

        // Another query starts at its top again.
        model.query = "clip 1"
        #expect(model.rows.count == 50)
    }

    @Test func filtersOnTheServerAndSortsHere() async throws {
        let setup = setUp(count: 0)
        defer { setup.tearDown() }
        let serverID = setup.fake.descriptor.id
        setup.fake.libraryItems["lib"] = [
            clip(5, on: serverID, title: "Clip 10", duration: 5000), clip(4, on: serverID, title: "Clip 9", duration: 9000, playCount: 1),
            clip(3, on: serverID, title: "Clip 2"), clip(2, on: serverID, title: "Clip 1", duration: 7000),
            clip(1, on: serverID, title: "Other", duration: 1000),
        ]
        setup.fake.nameFolders = ["5": "All/Trip", "1": "All/Clips"]
        let model = await setup.loaded()
        func ids() -> [String] { model.results.map(\.id) }

        model.query = "clip"
        #expect(ids() == ["5", "4", "3", "2"])
        #expect(model.results.first?.folderName == "Trip")
        #expect(model.folders.map(\.name) == ["Clips"])
        model.selectSort(LibrarySortOption(.duration))
        #expect(ids() == ["4", "2", "5", "3"])
        model.selectSort(LibrarySortOption(.duration, descending: false))
        #expect(ids() == ["5", "2", "4", "3"])
        model.selectSort(.titleAscending)
        #expect(ids() == ["2", "3", "4", "5"])
        model.selectSort(LibrarySortOption(.addedAt, descending: false))
        #expect(ids() == ["2", "3", "4", "5"])
        model.selectSort(LibraryNameSearchViewModel.defaultSort)

        setup.fake.forgetCalls()
        model.applyFilters(LibraryFilterState(watchStatus: .unwatched))
        #expect(ids().isEmpty)
        #expect(model.isFiltering)
        await model.filterMatches()
        #expect(ids() == ["5", "3", "2"])
        #expect(!model.isFiltering)
        #expect(setup.fake.calls == ["passing(4)"])

        // Typing on only narrows what was already asked about.
        model.query = "clip 1"
        #expect(ids() == ["5", "2"])
        await model.filterMatches()
        #expect(setup.fake.calls == ["passing(4)"])

        // Watched meanwhile: gone once the page is back.
        setup.fake.libraryItems["lib"]?[0] = clip(5, on: serverID, title: "Clip 10", duration: 5000, playCount: 1)
        await model.refresh()
        #expect(ids() == ["2"])

        setup.fake.namesError = FakeProviderError.notFound("server")
        model.query = "other"
        await model.filterMatches()
        #expect(model.filterError != nil)
        model.applyFilters(LibraryFilterState())
        #expect(ids() == ["1"])
        #expect(model.filterError == nil)
        #expect(!model.isFiltering)
    }

    @Test func namesKeptByAnOlderVersionAreReadAgain() throws {
        let store = LibraryNameStore(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let name = LibraryName(id: "1", title: "A", duration: 5, folder: "All/B")
        store.save(.init(readAt: .now, names: [name]), libraryID: "s|1")
        #expect(store.load(libraryID: "s|1")?.names == [name])
        let file = store.directory.appending(path: "s-1.json")
        try Data(#"{"readAt":1,"names":[{"id":"1","title":"A"}]}"#.utf8).write(to: file)
        #expect(store.load(libraryID: "s|1") == nil)
    }

    @Test func offeredWhereNamesAndFoldersAre() {
        let setup = setUp(count: 0)
        defer { setup.tearDown() }
        #expect(setup.service.offersNameSearch(in: setup.library))
    }
}
