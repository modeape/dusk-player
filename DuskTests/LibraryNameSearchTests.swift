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

    // MARK: Plex

    @Test func plexAsksTheLibraryItself() async throws {
        let transport = PlexSubtitleSearchRequestTests.RecordingTransport()
        let catalog = PlexCatalog(serverID: "machine", transport: transport)
        transport.response = Data(#"{"MediaContainer":{"size":2,"totalSize":9,"Metadata":[{"ratingKey":"3","title":"C","addedAt":5},{"ratingKey":"2","title":"B"}]}}"#.utf8)
        let page = try await catalog.names(libraryID: "7", start: 4, size: 2)
        #expect(page.names == [LibraryName(id: "3", title: "C"), LibraryName(id: "2", title: "B")])
        #expect(page.nextStart == 6)
        #expect(page.hasMore)

        transport.response = Data(#"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"3","key":"/library/metadata/3","type":"movie","subtype":"clip","title":"C"}]}}"#.utf8)
        let items = try await catalog.items(libraryID: "7", ids: ["3", "2"])
        #expect(items.map(\.id) == [MediaItemID(serverID: "machine", itemID: "3")])
        #expect(items.first?.isClip == true)

        #expect(transport.calls.map(\.path) == ["/library/sections/7/all", "/library/sections/7/all"])
        #expect(transport.calls.first?.query?.contains(URLQueryItem(name: "sort", value: "addedAt:desc")) == true)
        #expect(transport.calls.last?.query?.contains(URLQueryItem(name: "id", value: "3,2")) == true)
        _ = try await catalog.items(libraryID: "7", ids: [])
        #expect(transport.calls.count == 2)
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

    private func clip(_ number: Int, on serverID: String, title: String? = nil) -> MediaItem {
        FakeMedia.item(serverID: serverID, itemID: "\(number)", type: .clip, title: title ?? "Clip \(number)")
    }

    @Test func readsEveryNameOnceThenOnlyTheNewOnes() async throws {
        let setup = setUp(count: 3200)
        defer { setup.tearDown() }
        let serverID = setup.fake.descriptor.id

        // Typed before the names arrive: the results follow by themselves.
        let first = setup.model()
        first.query = "clip 31"
        #expect(first.matches.isEmpty)
        #expect(!first.hasAllNames)
        await setup.load(first)
        #expect(first.hasAllNames)
        #expect(first.nameCount == 3200)
        #expect(first.matches.first?.title == "Clip 3199")
        #expect(setup.requests() == ["names(0,3000)", "names(3000,3000)"])

        // The next visit takes the kept names and asks for recent ones only.
        let second = await setup.loaded()
        #expect(second.nameCount == 3200)
        #expect(setup.requests() == ["names(0,500)"])

        setup.fake.libraryItems["lib"]?.insert(clip(9000, on: serverID, title: "Brand New"), at: 0)
        await setup.load(second)
        second.query = "new"
        #expect(second.matches.map(\.id) == ["9000"])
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
        #expect(recent.matches.map(\.id) == ["1"])

        keep(hoursAgo: 25)
        let stale = await setup.loaded()
        stale.query = "old"
        #expect(stale.matches.isEmpty)
        stale.query = "clip"
        #expect(stale.matches.map(\.id) == ["1", "0"])

        keep(hoursAgo: 25)
        setup.fake.namesError = FakeProviderError.notFound("server")
        let offline = await setup.loaded()
        offline.query = "old"
        #expect(offline.matches.map(\.id) == ["1"])
        #expect(offline.error != nil)
        #expect(offline.hasAllNames)
    }

    @Test func fetchesOnlyTheListedRows() async throws {
        let setup = setUp(count: 180)
        defer { setup.tearDown() }
        let model = await setup.loaded()
        model.query = "clip"
        #expect(model.matches.count == 180)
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

    @Test func offeredWhereNamesAndFoldersAre() {
        let setup = setUp(count: 0)
        defer { setup.tearDown() }
        #expect(setup.service.offersNameSearch(in: setup.library))
    }
}
