import Foundation
import Testing
@testable import FotoSSD

struct CSVTests {
    @Test func quotingFollowsRFC4180() {
        #expect(CSV.encodeRecord(["a", "b,c", "d\"e", "f\r\ng", ""]) == "a,\"b,c\",\"d\"\"e\",\"f\r\ng\",\r\n")
    }

    @Test func parseRoundTripWithBOM() {
        var data = Data(CSV.byteOrderMark)
        data.append(Data(CSV.encodeRecord(["x", "y"]).utf8))
        data.append(Data(CSV.encodeRecord(["1, uno", "\"dos\""]).utf8))

        let parsed = CSV.parse(data)

        #expect(parsed.hasByteOrderMark)
        #expect(parsed.records == [["x", "y"], ["1, uno", "\"dos\""]])
        #expect(!parsed.hasIncompleteTail)
        #expect(parsed.completeByteCount == data.count)
    }

    @Test func quotedLineBreakDoesNotEndTheRecord() {
        let parsed = CSV.parse(Data(CSV.encodeRecord(["a\r\nb", "c"]).utf8))
        #expect(parsed.records == [["a\r\nb", "c"]])
    }

    @Test func incompleteLastLineIsIgnored() {
        let complete = Data(CSV.encodeRecord(["h1", "h2"]).utf8)
        for tail in ["x,y", "x,\"y\r\n", "\""] {
            var data = complete
            data.append(Data(tail.utf8))
            let parsed = CSV.parse(data)
            #expect(parsed.records == [["h1", "h2"]], "tail: \(tail)")
            #expect(parsed.hasIncompleteTail)
            #expect(parsed.completeByteCount == complete.count)
        }
    }
}

struct AlbumsIndexTests {
    private let now = TestData.creationDate
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func makeRoot() throws -> TemporaryDirectory {
        let tmp = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: DestinationLayout.tmpFolder(in: tmp.url), withIntermediateDirectories: true)
        return tmp
    }

    private func albumsFileText(_ root: URL) throws -> String {
        let data = try Data(contentsOf: DestinationLayout.albumsFile(in: root))
        #expect(data.starts(with: CSV.byteOrderMark))
        return String(decoding: data.dropFirst(CSV.byteOrderMark.count), as: UTF8.self)
    }

    @Test func firstAlbumCreatesTheIndexAndTheFolder() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }

        let folder = try AlbumFolderResolver(root: tmp.url).prepare(albumID: "A/L0/040", title: "Viaje: Chile", now: now, timeZone: utc)

        #expect(folder.name == "Viaje_ Chile")
        #expect(folder.wasRegisteredNow)
        #expect(folder.wasCreatedNow)
        #expect(try tmp.contents(of: tmp.url) == [".fotossd", "Viaje_ Chile"])
        #expect(try albumsFileText(tmp.url) ==
            "album_local_id,folder_name,album_title,created_at\r\n" +
            "A/L0/040,Viaje_ Chile,Viaje: Chile,2024-03-15T14:22:33Z\r\n")
        #expect(try tmp.contents(of: DestinationLayout.tmpFolder(in: tmp.url)).isEmpty)
    }

    @Test func sameAlbumAgainReusesItsFolderEvenIfRenamed() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let resolver = AlbumFolderResolver(root: tmp.url)

        _ = try resolver.prepare(albumID: "A", title: "Viajes", now: now, timeZone: utc)
        let again = try resolver.prepare(albumID: "A", title: "Viajes 2024", now: now, timeZone: utc)

        #expect(again.name == "Viajes")
        #expect(!again.wasRegisteredNow)
        #expect(!again.wasCreatedNow)
        #expect(try AlbumsIndexFile.read(root: tmp.url).entries.count == 1)
        #expect(try resolver.plan(albumID: "A", title: "Otro nombre") == AlbumFolderPlan(folderName: "Viajes", isRegistered: true))
    }

    @Test func registeredFolderDeletedOnThePCIsRecreated() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let resolver = AlbumFolderResolver(root: tmp.url)
        let first = try resolver.prepare(albumID: "A", title: "Viajes", now: now, timeZone: utc)
        try FileManager.default.removeItem(at: first.url)

        let again = try resolver.prepare(albumID: "A", title: "Viajes", now: now, timeZone: utc)

        #expect(again.name == "Viajes")
        #expect(again.wasCreatedNow)
        #expect(!again.wasRegisteredNow)
    }

    @Test func differentAlbumsWithTheSameNameGetSuffixes() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let resolver = AlbumFolderResolver(root: tmp.url)

        let first = try resolver.prepare(albumID: "A", title: "Viajes", now: now, timeZone: utc)
        let second = try resolver.prepare(albumID: "B", title: "viajes", now: now, timeZone: utc)
        let third = try resolver.prepare(albumID: "C", title: "Viajes:", now: now, timeZone: utc)  // "Viajes_": different

        #expect(first.name == "Viajes")
        #expect(second.name == "viajes (2)")
        #expect(third.name == "Viajes_")
        #expect(try AlbumsIndexFile.read(root: tmp.url).entries.map(\.folderName) == ["Viajes", "viajes (2)", "Viajes_"])
    }

    @Test func foreignFolderIsNeverReused() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let foreign = tmp.url.appendingPathComponent("Favoritos", isDirectory: true)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
        try Data("mío".utf8).write(to: foreign.appendingPathComponent("nota.txt"))

        let folder = try AlbumFolderResolver(root: tmp.url).prepare(albumID: "F", title: "Favoritos", now: now, timeZone: utc)

        #expect(folder.name == "Favoritos (2)")
        #expect(try tmp.contents(of: foreign) == ["nota.txt"])
    }

    @Test func internalFolderNameIsNeverUsed() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }

        let folder = try AlbumFolderResolver(root: tmp.url).prepare(albumID: "X", title: ".FotoSSD", now: now, timeZone: utc)

        #expect(folder.name == ".FotoSSD (2)")
    }

    @Test func titleWithCommasAndQuotesRoundTrips() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let title = "Fiestas, \"patrias\" 2024"

        _ = try AlbumFolderResolver(root: tmp.url).prepare(albumID: "A", title: title, now: now, timeZone: utc)
        let entry = try #require(try AlbumsIndexFile.read(root: tmp.url).entries.first)

        #expect(entry.albumTitle == title)
        #expect(entry.folderName == "Fiestas, _patrias_ 2024")
    }

    @Test func incompleteLastRowIsTruncatedBeforeAppending() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let resolver = AlbumFolderResolver(root: tmp.url)
        _ = try resolver.prepare(albumID: "A", title: "Uno", now: now, timeZone: utc)
        let url = DestinationLayout.albumsFile(in: tmp.url)
        try DurableIO.append(Data("B,Dos,Do".utf8), to: url)  // cut while writing

        let snapshot = try AlbumsIndexFile.read(root: tmp.url)
        #expect(snapshot.hasIncompleteTail)
        #expect(snapshot.entries.count == 1)

        _ = try resolver.prepare(albumID: "C", title: "Tres", now: now, timeZone: utc)
        let after = try AlbumsIndexFile.read(root: tmp.url)

        #expect(!after.hasIncompleteTail)
        #expect(after.entries.map(\.albumLocalID) == ["A", "C"])
    }

    @Test func corruptedIndexIsReportedAndNotModified() throws {
        let tmp = try makeRoot()
        defer { tmp.remove() }
        let url = DestinationLayout.albumsFile(in: tmp.url)
        let original = Data("esto,no,es,el,encabezado\r\n".utf8)
        try original.write(to: url)

        #expect(throws: AlbumsIndexError.self) {
            _ = try AlbumFolderResolver(root: tmp.url).prepare(albumID: "A", title: "Uno", now: now, timeZone: utc)
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(CopyError.from(AlbumsIndexError.corrupted("x")) == .albumsIndexCorrupted)
    }
}
