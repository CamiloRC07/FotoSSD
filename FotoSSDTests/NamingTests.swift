import Foundation
import Testing
@testable import FotoSSD

struct AlbumFolderNamingTests {
    @Test(arguments: [
        ("Viaje: París/Roma?", "Viaje_ París_Roma_"),
        ("a\\b*c\"d<e>f|g", "a_b_c_d_e_f_g"),
        ("Tab\there", "Tab_here"),
        ("Línea\u{0001}fin\u{007F}", "Línea_fin_"),
        ("Fotos.  . ", "Fotos"),
        ("Vacaciones 2024 ", "Vacaciones 2024"),
        ("  Espacio inicial", "  Espacio inicial"),
        ("...", "Sin título"),
        ("", "Sin título"),
        ("🌴 Playa", "🌴 Playa"),
    ])
    func forbiddenControlAndTrailingCharacters(input: String, expected: String) {
        #expect(AlbumFolderNaming.sanitize(input) == expected)
    }

    @Test(arguments: [
        ("CON", "CON_"),
        ("con", "con_"),
        ("Nul", "Nul_"),
        ("PRN", "PRN_"),
        ("AUX ", "AUX_"),
        ("COM1", "COM1_"),
        ("LPT9", "LPT9_"),
        ("NUL.txt", "NUL_.txt"),
        ("CON .x", "CON_ .x"),
        ("COM0", "COM0"),
        ("CONSOLE", "CONSOLE"),
        ("Mi CON", "Mi CON"),
    ])
    func windowsReservedNames(input: String, expected: String) {
        #expect(AlbumFolderNaming.sanitize(input) == expected)
    }

    @Test func longTitlesAreCutAt100Characters() {
        #expect(AlbumFolderNaming.sanitize(String(repeating: "a", count: 150)) == String(repeating: "a", count: 100))
        // The cut leaves a trailing space: it is removed too.
        let title = String(repeating: "b", count: 99) + " resto del título"
        #expect(AlbumFolderNaming.sanitize(title) == String(repeating: "b", count: 99))
        // Characters, not bytes: emoji count as one.
        #expect(AlbumFolderNaming.sanitize(String(repeating: "📷", count: 120)).count == 100)
    }

    @Test func resultIsNFC() {
        let decomposed = "Cafe\u{0301}"
        let result = AlbumFolderNaming.sanitize(decomposed)
        #expect(Array(result.unicodeScalars) == Array("Caf\u{00E9}".unicodeScalars))
    }

    @Test func collisionsGetNumberedSuffixes() {
        #expect(AlbumFolderNaming.uniqueName("Viajes", taken: []) == "Viajes")
        #expect(AlbumFolderNaming.uniqueName("Viajes", taken: ["Otro"]) == "Viajes")
        #expect(AlbumFolderNaming.uniqueName("Viajes", taken: ["Viajes"]) == "Viajes (2)")
        #expect(AlbumFolderNaming.uniqueName("Viajes", taken: ["Viajes", "Viajes (2)"]) == "Viajes (3)")
    }

    @Test func collisionsIgnoreCaseAndNormalization() {
        #expect(AlbumFolderNaming.uniqueName("Viajes", taken: ["VIAJES"]) == "Viajes (2)")
        #expect(AlbumFolderNaming.uniqueName("Viajes", taken: ["viajes", "viajes (2)"]) == "Viajes (3)")
        #expect(AlbumFolderNaming.uniqueName("Caf\u{00E9}", taken: ["CAFE\u{0301}"]) == "Caf\u{00E9} (2)")
    }
}

struct FileNamingTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test func dateUsesTheGivenTimeZone() throws {
        let date = TestData.creationDate  // 2024-03-15 14:22:33 UTC
        #expect(FileNaming.dateStamp(date, timeZone: utc) == "2024-03-15_142233")
        #expect(FileNaming.dateStamp(date, timeZone: TimeZone(secondsFromGMT: -3 * 3600)!) == "2024-03-15_112233")
        // Crossing midnight changes the day.
        #expect(FileNaming.dateStamp(date, timeZone: TimeZone(secondsFromGMT: 10 * 3600)!) == "2024-03-16_002233")
        // Chile was on summer time (-03:00) on that date.
        let santiago = try #require(TimeZone(identifier: "America/Santiago"))
        #expect(FileNaming.dateStamp(date, timeZone: santiago) == "2024-03-15_112233")
    }

    @Test func dateIsUnaffectedByMidnightAndSingleDigits() {
        let date = Date(timeIntervalSince1970: 1_704_070_805)  // 2024-01-01 01:00:05 UTC
        #expect(FileNaming.dateStamp(date, timeZone: utc) == "2024-01-01_010005")
    }

    @Test func missingDateIsSinFecha() {
        #expect(FileNaming.dateStamp(nil, timeZone: utc) == "sin-fecha")
        #expect(FileNaming.baseName(dateStamp: FileNaming.dateStamp(nil, timeZone: utc), sha256: String(repeating: "ab", count: 32))
                == "sin-fecha_abababababab")
    }

    @Test func baseNameUsesTwelveLowercaseHexCharacters() {
        let sha = "9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08"
        #expect(FileNaming.baseName(dateStamp: "2024-03-15_142233", sha256: sha) == "2024-03-15_142233_9f86d081884c")
    }

    @Test(arguments: [
        ("IMG_0001.HEIC", "HEIC"),
        ("IMG_0001.heic", "heic"),
        ("IMG_0001.Jpg", "Jpg"),
        ("archivo.con.puntos.DNG", "DNG"),
        ("IMG_0001.MOV", "MOV"),
    ])
    func extensionKeepsItsCase(filename: String, expected: String) {
        #expect(FileNaming.originalExtension(filename) == expected)
        let resolved = FileNaming.fileExtension(originalFilename: filename, uniformTypeIdentifier: "public.jpeg")
        #expect(resolved.ext == expected)
        #expect(!resolved.usedFallback)
    }

    @Test(arguments: ["sinextension", ".oculto", "termina.", "raro.ex t", "muy.largaextension1"])
    func unusableExtensionsFallBackToTheType(filename: String) {
        #expect(FileNaming.originalExtension(filename) == nil)
        let (ext, usedFallback) = FileNaming.fileExtension(originalFilename: filename, uniformTypeIdentifier: "public.jpeg")
        #expect(ext == "JPEG")
        #expect(usedFallback)
    }

    @Test func livePhotoVideoSharesThePhotoBaseName() {
        let base = FileNaming.baseName(dateStamp: "2024-03-15_142233", sha256: "9f86d081884c7d65")
        #expect(FileNaming.fileName(base: base, fileExtension: "HEIC") == "2024-03-15_142233_9f86d081884c.HEIC")
        #expect(FileNaming.fileName(base: base, fileExtension: "MOV") == "2024-03-15_142233_9f86d081884c.MOV")
    }

    @Test func collisionSuffixGoesBeforeTheExtension() {
        #expect(FileNaming.fileName(base: "b", collisionIndex: 2, fileExtension: "HEIC") == "b_2.HEIC")
        #expect(FileNaming.fileName(base: "b", collisionIndex: 3, fileExtension: "") == "b_3")
    }
}

struct AlbumOrderingTests {
    @Test func recentsFirstThenSmartThenUserAndNoEmptyAlbums() {
        let albums = [
            AlbumSummary(id: "u2", title: "Zoológico", kind: .user, photoCount: 3),
            AlbumSummary(id: "s1", title: "Selfies", kind: .smart, photoCount: 2),
            AlbumSummary(id: "u1", title: "álbum 10", kind: .user, photoCount: 1),
            AlbumSummary(id: "u3", title: "álbum 9", kind: .user, photoCount: 1),
            AlbumSummary(id: "r", title: "Recientes", kind: .allPhotos, photoCount: 9),
            AlbumSummary(id: "s0", title: "Favoritos", kind: .smart, photoCount: 1),
            AlbumSummary(id: "e", title: "Vacío", kind: .user, photoCount: 0),
            AlbumSummary(id: "v", title: "Videos", kind: .smart, photoCount: 0),
        ]
        #expect(AlbumOrdering.visible(albums).map(\.id) == ["r", "s0", "s1", "u3", "u1", "u2"])
    }
}
