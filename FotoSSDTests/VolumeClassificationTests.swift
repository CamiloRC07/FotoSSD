import Foundation
import Testing
@testable import FotoSSD

struct VolumeFormatTests {
    @Test func exFATIsRecognizedByTypeOrDescription() {
        #expect(VolumeFormat.classify(typeName: "exfat", formatDescription: nil) == .exFAT)
        #expect(VolumeFormat.classify(typeName: "ExFAT", formatDescription: nil) == .exFAT)
        #expect(VolumeFormat.classify(typeName: "lifs", formatDescription: "ExFAT") == .exFAT)
    }

    @Test func knownNonExFATTypesWarn() {
        let apfs = VolumeFormat.classify(typeName: "apfs", formatDescription: nil)
        #expect(apfs == .other("APFS"))
        #expect(apfs.showsWindowsWarning)
        #expect(VolumeFormat.classify(typeName: "msdos", formatDescription: nil) == .other("FAT32 (MS-DOS)"))
        #expect(VolumeFormat.classify(typeName: "hfs", formatDescription: nil).showsWindowsWarning)
        #expect(VolumeFormat.classify(typeName: nil, formatDescription: "APFS (Case-sensitive)") == .other("APFS (Case-sensitive)"))
    }

    @Test func unrecognizedTypeDoesNotWarn() {
        let unknown = VolumeFormat.classify(typeName: "lifs", formatDescription: nil)
        #expect(unknown == .unknown("lifs"))
        #expect(!unknown.showsWindowsWarning)
        #expect(unknown.label == "No se pudo determinar (lifs)")

        let nothing = VolumeFormat.classify(typeName: nil, formatDescription: "")
        #expect(nothing == .unknown(nil))
        #expect(nothing.label == "No se pudo determinar")
        #expect(!VolumeFormat.exFAT.showsWindowsWarning)
    }
}

struct VolumeInfoTests {
    @Test func availablePrefersImportantUsageWhenPositive() {
        #expect(VolumeInfo.availableBytes(important: 500, plain: 400) == 500)
        #expect(VolumeInfo.availableBytes(important: 0, plain: 400) == 400)
        #expect(VolumeInfo.availableBytes(important: nil, plain: 400) == 400)
        #expect(VolumeInfo.availableBytes(important: 0, plain: nil) == 0)
        #expect(VolumeInfo.availableBytes(important: nil, plain: nil) == nil)
    }

    @Test func relativePathFromVolumeRoot() {
        let root = URL(fileURLWithPath: "/Volumes/SSD", isDirectory: true)
        #expect(VolumeInfo.relativePath(of: root, volumeRoot: root) == "/")
        #expect(VolumeInfo.relativePath(of: URL(fileURLWithPath: "/Volumes/SSD/Fotos/iPhone", isDirectory: true), volumeRoot: root) == "/Fotos/iPhone")
        #expect(VolumeInfo.relativePath(of: URL(fileURLWithPath: "/Other/Fotos", isDirectory: true), volumeRoot: root) == "/Fotos")
        #expect(VolumeInfo.relativePath(of: URL(fileURLWithPath: "/X/Fotos", isDirectory: true), volumeRoot: nil) == "/Fotos")
    }

    @Test func readsTheSimulatorVolume() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let info = try VolumeInfo.read(at: tmp.url)
        #expect(!info.name.isEmpty)
        #expect((info.totalBytes ?? 0) > 0)
        #expect(info.diagnostics.contains("type="))
    }
}

struct VolumeLocalityTests {
    @Test func differentIdentifiersAreExternal() {
        let result = VolumeLocality.classify(folderID: NSNumber(value: 2), folderCapacity: 100, appID: NSNumber(value: 1), appCapacity: 200)
        #expect(result == .external)
    }

    @Test func sameIdentifierIsInternal() {
        let result = VolumeLocality.classify(folderID: NSNumber(value: 1), folderCapacity: 200, appID: NSNumber(value: 1), appCapacity: 200)
        #expect(result == .internalStorage)
        let noCapacity = VolumeLocality.classify(folderID: NSNumber(value: 1), folderCapacity: nil, appID: NSNumber(value: 1), appCapacity: 200)
        #expect(noCapacity == .internalStorage)
    }

    @Test func missingOrInconsistentDataIsUndetermined() {
        let missing = VolumeLocality.classify(folderID: nil, folderCapacity: 100, appID: NSNumber(value: 1), appCapacity: 200)
        guard case .undetermined = missing else {
            Issue.record("expected undetermined, got \(missing)")
            return
        }
        let inconsistent = VolumeLocality.classify(folderID: NSNumber(value: 1), folderCapacity: 100, appID: NSNumber(value: 1), appCapacity: 200)
        guard case .undetermined = inconsistent else {
            Issue.record("expected undetermined, got \(inconsistent)")
            return
        }
    }

    @Test func appTemporaryFolderIsInternal() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        #expect(VolumeLocality.detect(folder: tmp.url) == .internalStorage)
    }
}

struct DestinationErrorTests {
    private static let all: [DestinationError] = [
        .accessDenied, .notReachable, .notExternal, .readOnly, .diskFull, .permissionDenied,
        .markerCorrupted, .markerUnsupportedVersion(2), .markerMismatch, .verifyMismatch,
        .bookmarkCreateFailed, .database, .io(code: 5),
    ]

    @Test func everyErrorHasSpanishTextAndAnAction() {
        for error in Self.all {
            #expect(!error.problem.isEmpty, "\(error)")
            #expect(!error.suggestion.isEmpty, "\(error)")
            #expect(["Elegir carpeta", "Comprobar de nuevo"].contains(error.recoveryActionTitle))
        }
        #expect(DestinationError.notReachable.recovery == .recheck)
        #expect(DestinationError.notExternal.recovery == .chooseFolder)
    }

    @Test func errnoMapping() {
        #expect(DestinationError.fromErrno(EROFS) == .readOnly)
        #expect(DestinationError.fromErrno(ENOSPC) == .diskFull)
        #expect(DestinationError.fromErrno(EACCES) == .permissionDenied)
        #expect(DestinationError.fromErrno(EPERM) == .permissionDenied)
        #expect(DestinationError.fromErrno(ENOENT) == .notReachable)
        #expect(DestinationError.fromErrno(ENXIO) == .notReachable)
        #expect(DestinationError.fromErrno(EIO) == .io(code: Int(EIO)))
    }

    @Test func foundationErrorMapping() {
        #expect(DestinationError.from(CocoaError(.fileWriteVolumeReadOnly)) == .readOnly)
        #expect(DestinationError.from(CocoaError(.fileWriteOutOfSpace)) == .diskFull)
        #expect(DestinationError.from(CocoaError(.fileWriteNoPermission)) == .permissionDenied)
        #expect(DestinationError.from(POSIXError(.ENOSPC)) == .diskFull)
        #expect(DestinationError.from(FileIOError(operation: "write", path: "/x", code: EROFS)) == .readOnly)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
        ])
        #expect(DestinationError.from(wrapped) == .permissionDenied)
        #expect(DestinationError.from(DestinationError.markerMismatch) == .markerMismatch)
    }
}
