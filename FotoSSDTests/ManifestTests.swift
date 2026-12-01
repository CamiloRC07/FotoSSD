import Foundation
import Testing
@testable import FotoSSD

/// Spec §5.3: manifest.csv (BOM, CRLF, RFC 4180 escaping, tolerant parser with truncation).
struct ManifestTests {
    private func row(_ asset: String, _ resource: ManifestResource = .photo, file: String? = nil, sha: String? = nil, original: String = "IMG_0001.HEIC") -> ManifestRow {
        ManifestRow(
            fileName: file ?? "2024-03-15_142233_\(asset.prefix(4)).HEIC",
            sha256: sha ?? String(repeating: "a", count: 64),
            sizeBytes: 1234,
            resource: resource,
            originalFilename: original,
            assetLocalID: asset,
            creationDate: "2024-03-15T14:22:33-03:00",
            albumLocalID: "ALBUM/L0/040",
            copiedAt: "2026-12-01T18:13:14-03:00",
            appBuild: "42"
        )
    }

    @Test func newFileHasBOMHeaderAndCRLF() {
        let data = ManifestFile.encodeNewFile(with: [row("A1")])
        let bytes = [UInt8](data)

        #expect(Array(bytes.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let text = String(decoding: bytes.dropFirst(3), as: UTF8.self)
        #expect(text.hasPrefix("file_name,sha256,size_bytes,resource,original_filename,asset_local_id,creation_date,album_local_id,copied_at,app_build\r\n"))
        #expect(text.hasSuffix("\r\n"))
        // Every line break is CRLF: no bare LF.
        #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(text.components(separatedBy: "\r\n").count == 3)  // header, row, trailing empty
    }

    @Test func commasAndQuotesAreEscapedAndRoundTrip() throws {
        let tricky = row("A/L0/001", original: "Foto, \"especial\".HEIC")
        let encoded = String(decoding: ManifestFile.encode([tricky]), as: UTF8.self)
        #expect(encoded.contains("\"Foto, \"\"especial\"\".HEIC\""))

        let parsed = CSV.parse(ManifestFile.encodeNewFile(with: [tricky]))
        #expect(parsed.records.count == 2)
        #expect(ManifestFile.row(from: parsed.records[1]) == tricky)
    }

    @Test func truncatedLastLineIsReportedAndRepaired() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let complete = ManifestFile.encodeNewFile(with: [row("A1"), row("B2")])
        var damaged = complete
        damaged.append(Data(CSV.encodeRecord(row("C3").fields).utf8).prefix(40))  // cut mid-row
        try damaged.write(to: ManifestFile.url(in: tmp.url))

        let snapshot = try ManifestFile.read(albumFolder: tmp.url)
        #expect(snapshot.rows.map(\.assetLocalID) == ["A1", "B2"])
        #expect(snapshot.hasIncompleteTail)
        #expect(snapshot.completeByteCount == complete.count)

        try ManifestFile.repairTail(albumFolder: tmp.url, snapshot: snapshot)
        #expect(try Data(contentsOf: ManifestFile.url(in: tmp.url)) == complete)
    }

    @Test func wrongHeaderOrInvalidRowIsCorruptedAndUntouched() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let url = ManifestFile.url(in: tmp.url)

        let wrongHeader = Data("\u{FEFF}nombre,hash\r\nx,y\r\n".utf8)
        try wrongHeader.write(to: url)
        #expect(throws: ManifestError.self) { _ = try ManifestFile.read(albumFolder: tmp.url) }
        #expect(try Data(contentsOf: url) == wrongHeader)

        var badRow = ManifestFile.encodeNewFile(with: [row("A1")])
        badRow.append(Data("x.HEIC,not-a-hash,12,photo,IMG.HEIC,B2,,ALBUM,now,42\r\n".utf8))
        try badRow.write(to: url)
        #expect(throws: ManifestError.self) { _ = try ManifestFile.read(albumFolder: tmp.url) }
        #expect(try Data(contentsOf: url) == badRow)
    }

    @Test func missingFileIsEmptySnapshot() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let snapshot = try ManifestFile.read(albumFolder: tmp.url)
        #expect(!snapshot.fileExists)
        #expect(snapshot.rows.isEmpty)
    }

    @Test func writerCreatesThenAppendsWithoutDuplicates() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let tmpFolder = tmp.url.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpFolder, withIntermediateDirectories: true)
        let writer = ManifestWriter(albumFolder: tmp.url, tmpFolder: tmpFolder, snapshot: .missing)

        #expect(try writer.append([row("A1"), row("A1", .liveVideo, file: "a.MOV")]).count == 2)
        #expect(try writer.append([row("B2")]).count == 1)
        // The same file for the same asset is never written twice.
        #expect(try writer.append([row("B2"), row("C3")]).map(\.assetLocalID) == ["C3"])

        let snapshot = try ManifestFile.read(albumFolder: tmp.url)
        #expect(snapshot.rows.map(\.assetLocalID) == ["A1", "A1", "B2", "C3"])
        #expect(!snapshot.hasIncompleteTail)
        #expect(try tmp.contents(of: tmpFolder).isEmpty)
    }

    @Test func writerCutsAnIncompleteTailBeforeAppending() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let complete = ManifestFile.encodeNewFile(with: [row("A1")])
        var damaged = complete
        damaged.append(Data("2024-03-15_1422".utf8))
        try damaged.write(to: ManifestFile.url(in: tmp.url))

        let snapshot = try ManifestFile.read(albumFolder: tmp.url)
        let writer = ManifestWriter(albumFolder: tmp.url, tmpFolder: tmp.url, snapshot: snapshot)
        try writer.append([row("B2")])

        var expected = complete
        expected.append(ManifestFile.encode([row("B2")]))
        #expect(try Data(contentsOf: ManifestFile.url(in: tmp.url)) == expected)
    }

    @Test func indexIgnoresRowsWithoutFileAndKeepsTheLastRow() {
        let rows = [
            row("A1", file: "old.HEIC", sha: String(repeating: "1", count: 64)),
            row("A1", file: "new.HEIC", sha: String(repeating: "2", count: 64)),
            row("B2", file: "gone.HEIC"),
            row("C3", file: "c.HEIC"),
            row("C3", .liveVideo, file: "c.MOV"),
        ]
        let index = ManifestIndex(rows: rows, existingFiles: ["old.HEIC", "new.HEIC", "c.HEIC", "c.MOV"])

        #expect(index.entry("A1", .photo)?.fileName == "new.HEIC")
        #expect(index.entry("B2", .photo) == nil)
        #expect(index.missingFileRows == 1)
        #expect(index.covers(assetLocalID: "C3", isLivePhoto: true))
        #expect(index.covers(assetLocalID: "A1", isLivePhoto: false))
        #expect(!index.covers(assetLocalID: "A1", isLivePhoto: true))  // video row missing
    }
}
