import Foundation
import Testing
@testable import FotoSSD

/// Spec §7.1 steps 2–7 with a fake photo source in a temporary folder.
struct ItemPipelineTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private struct Layout {
        let tmp: TemporaryDirectory
        var root: URL { tmp.url }
        var album: URL { tmp.url.appendingPathComponent("Álbum", isDirectory: true) }
        var tmpFolder: URL { DestinationLayout.tmpFolder(in: tmp.url) }

        init() throws {
            tmp = try TemporaryDirectory()
            try FileManager.default.createDirectory(at: DestinationLayout.tmpFolder(in: tmp.url), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: tmp.url.appendingPathComponent("Álbum", isDirectory: true), withIntermediateDirectories: true)
        }

        func albumFiles() throws -> [String] { try tmp.contents(of: album) }
        func tmpFiles() throws -> [String] { try tmp.contents(of: tmpFolder) }
    }

    private func pipeline(_ source: FakePhotoSource, fileSystem: any CopyFileSystem = DurableCopyFileSystem()) -> ItemPipeline {
        ItemPipeline(source: source, fileSystem: fileSystem, timeZone: utc)
    }

    @Test func livePhotoIsCopiedVerifiedAndNamed() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.livePhoto()
        let source = FakePhotoSource(assets: [asset])
        let photoData = asset.resources[0].1
        let videoData = asset.resources[1].1
        let base = "2024-03-15_142233_" + TestData.hash12(photoData)

        let result = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)

        #expect(result.photo.fileName == base + ".HEIC")
        #expect(result.photo.outcome == .copied)
        #expect(result.photo.sha256 == TestData.sha256(photoData))
        #expect(result.photo.sizeBytes == Int64(photoData.count))
        #expect(result.photo.collisionIndex == nil)
        let video = try #require(result.video)
        // The video uses the photo's base name (photo hash), with its own extension.
        #expect(video.fileName == base + ".MOV")
        #expect(video.sha256 == TestData.sha256(videoData))
        #expect(video.outcome == .copied)
        #expect(result.warnings.isEmpty)

        #expect(try layout.albumFiles() == [base + ".HEIC", base + ".MOV"])
        #expect(try Data(contentsOf: layout.album.appendingPathComponent(base + ".HEIC")) == photoData)
        #expect(try Data(contentsOf: layout.album.appendingPathComponent(base + ".MOV")) == videoData)
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func extensionCaseIsKept() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.stillPhoto(filename: "IMG_0002.jpg")
        let source = FakePhotoSource(assets: [asset])

        let result = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)

        #expect(result.photo.fileName.hasSuffix(".jpg"))
        #expect(result.video == nil)
    }

    @Test func photoWithoutDateIsSinFecha() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.stillPhoto(date: nil)
        let source = FakePhotoSource(assets: [asset])

        let result = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)

        #expect(result.photo.fileName == "sin-fecha_" + TestData.hash12(asset.resources[0].1) + ".JPG")
    }

    @Test func corruptedWriteIsDetectedAndNothingIsKept() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.livePhoto()
        let source = FakePhotoSource(assets: [asset])

        await #expect(throws: CopyError.hashMismatch) {
            _ = try await pipeline(source, fileSystem: CorruptingFileSystem())
                .copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)
        }
        #expect(try layout.albumFiles().isEmpty)
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func sameContentAlreadyThereIsNotDuplicated() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.livePhoto()
        let source = FakePhotoSource(assets: [asset])

        let first = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)
        let second = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)

        #expect(second.photo.outcome == .alreadyExisted)
        #expect(second.video?.outcome == .alreadyExisted)
        #expect(second.photo.fileName == first.photo.fileName)
        #expect(second.video?.fileName == first.video?.fileName)
        #expect(try layout.albumFiles().count == 2)
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func nameTakenByDifferentContentGetsSuffix() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.livePhoto()
        let source = FakePhotoSource(assets: [asset])
        let base = "2024-03-15_142233_" + TestData.hash12(asset.resources[0].1)
        let squatter = Data("otro contenido".utf8)
        try squatter.write(to: layout.album.appendingPathComponent(base + ".HEIC"))

        let result = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)

        #expect(result.photo.fileName == base + "_2.HEIC")
        #expect(result.photo.collisionIndex == 2)
        #expect(result.photo.outcome == .copied)
        // The video follows the photo's final base name.
        #expect(result.video?.fileName == base + "_2.MOV")
        #expect(try Data(contentsOf: layout.album.appendingPathComponent(base + ".HEIC")) == squatter)
        #expect(try Data(contentsOf: layout.album.appendingPathComponent(base + "_2.HEIC")) == asset.resources[0].1)
        #expect(try layout.albumFiles() == [base + ".HEIC", base + "_2.HEIC", base + "_2.MOV"])
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func noPhotoResourceFails() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let id = "ONLY-VIDEO"
        let asset = FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: id, creationDate: TestData.creationDate, isLivePhoto: true),
            resources: [(TestData.resource(id, .pairedVideo, "IMG_9.MOV"), TestData.bytes(100, seed: 9))]
        )

        await #expect(throws: CopyError.noOriginalResource) {
            _ = try await pipeline(FakePhotoSource(assets: [asset]))
                .copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)
        }
        #expect(try layout.albumFiles().isEmpty)
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func alternatePhotoIsIgnoredWithAWarning() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let id = "RAW-JPEG"
        let asset = FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: id, creationDate: TestData.creationDate, isLivePhoto: false),
            resources: [
                (TestData.resource(id, .photo, "DSC_1.JPG", uti: "public.jpeg"), TestData.bytes(2_000, seed: 4)),
                (TestData.resource(id, .alternatePhoto, "DSC_1.NEF", uti: "com.nikon.raw-image"), TestData.bytes(3_000, seed: 5)),
            ]
        )

        let result = try await pipeline(FakePhotoSource(assets: [asset]))
            .copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)

        #expect(result.warnings.count == 1)
        #expect(result.video == nil)
        #expect(try layout.albumFiles() == [result.photo.fileName])
    }

    @Test func photosFailureMidStreamLeavesNothing() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.livePhoto()
        let source = FakePhotoSource(assets: [asset], failAfterChunks: (count: 3, error: PhotoSourceError.notLocal))

        await #expect(throws: CopyError.resourceNotLocal) {
            _ = try await pipeline(source).copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)
        }
        #expect(try layout.albumFiles().isEmpty)
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func fullDiskIsADestinationErrorAndLeavesNothing() async throws {
        let layout = try Layout()
        defer { layout.tmp.remove() }
        let asset = TestData.livePhoto()

        await #expect(throws: CopyError.destination(.diskFull)) {
            _ = try await pipeline(FakePhotoSource(assets: [asset]), fileSystem: FullDiskFileSystem())
                .copy(asset: asset.info, albumFolder: layout.album, tmpFolder: layout.tmpFolder)
        }
        #expect(try layout.albumFiles().isEmpty)
        #expect(try layout.tmpFiles().isEmpty)
    }

    @Test func streamingDigestMatchesCryptoKitOnLargeFiles() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let url = tmp.url.appendingPathComponent("big.bin")
        let data = TestData.bytes(3 * 1024 * 1024 + 123, seed: 7)  // more than one 1 MB read block
        try DurableIO.createFile(at: url, contents: data)

        let digest = try DurableIO.digest(of: url, bypassCache: true)

        #expect(digest == FileDigest(sha256: TestData.sha256(data), size: Int64(data.count)))
    }
}

/// M2 test copy end to end: destination check, `albums.csv`, album folder, newest photo.
struct SinglePhotoCopyTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let album = AlbumSummary(id: "ALBUM/L0/040", title: "Viaje: Chile ", kind: .user, photoCount: 2)

    private func prepared() throws -> (TemporaryDirectory, String) {
        let tmp = try TemporaryDirectory()
        let prepared = try DestinationService(localityCheck: { _ in .external }).prepare(root: tmp.url)
        return (tmp, prepared.marker.id)
    }

    @Test func copiesTheNewestPhotoIntoTheAlbumFolder() async throws {
        let (tmp, id) = try prepared()
        defer { tmp.remove() }
        let older = TestData.stillPhoto(id: "OLD", date: TestData.creationDate.addingTimeInterval(-86_400))
        let newer = TestData.livePhoto(id: "NEW")
        let source = FakePhotoSource(assets: [older, newer], albumAssets: [album.id: ["OLD", "NEW"]])

        let report = try await SinglePhotoCopy(source: source, timeZone: utc).run(album: album, root: tmp.url, destinationID: id)

        #expect(report.item.asset.localIdentifier == "NEW")
        #expect(report.albumFolder.name == "Viaje_ Chile")
        #expect(try tmp.contents(of: tmp.url) == [".fotossd", "Viaje_ Chile"])
        #expect(try tmp.contents(of: report.albumFolder.url) == report.item.files.map(\.fileName).sorted())
        #expect(try AlbumsIndexFile.read(root: tmp.url).entries.map(\.albumLocalID) == [album.id])
        #expect(try tmp.contents(of: DestinationLayout.tmpFolder(in: tmp.url)).isEmpty)
    }

    @Test func wrongDestinationIsRejectedBeforeWriting() async throws {
        let (tmp, _) = try prepared()
        defer { tmp.remove() }
        let source = FakePhotoSource(assets: [TestData.livePhoto(id: "NEW")], albumAssets: [album.id: ["NEW"]])

        await #expect(throws: CopyError.destination(.markerMismatch)) {
            _ = try await SinglePhotoCopy(source: source, timeZone: utc)
                .run(album: album, root: tmp.url, destinationID: UUID().uuidString.lowercased())
        }
        #expect(try tmp.contents(of: tmp.url) == [".fotossd"])
    }

    @Test func emptyAlbumAndMissingPermissionAreReported() async throws {
        let (tmp, id) = try prepared()
        defer { tmp.remove() }

        await #expect(throws: CopyError.albumHasNoPhotos) {
            _ = try await SinglePhotoCopy(source: FakePhotoSource(albumAssets: [album.id: []]), timeZone: utc)
                .run(album: album, root: tmp.url, destinationID: id)
        }
        await #expect(throws: CopyError.photosNotAuthorized) {
            _ = try await SinglePhotoCopy(source: FakePhotoSource(authorization: .denied), timeZone: utc)
                .run(album: album, root: tmp.url, destinationID: id)
        }
        #expect(try tmp.contents(of: tmp.url) == [".fotossd"])
    }
}
