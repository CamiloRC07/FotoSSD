import Darwin
import Foundation

/// What the user can do about a destination problem (spec §13.1: every error has a concrete action).
enum DestinationRecovery: Equatable, Sendable {
    /// Pick a (possibly different) folder with the document picker.
    case chooseFolder
    /// Reconnect the SSD and check again.
    case recheck
}

/// Destination problems, each with a Spanish message and a concrete action.
enum DestinationError: Error, Equatable, Sendable {
    /// `startAccessingSecurityScopedResource()` returned false.
    case accessDenied
    /// The folder or its volume is not there (SSD disconnected, folder deleted…).
    case notReachable
    /// The folder is on the iPhone's internal storage or a cloud provider, not on an external disk.
    case notExternal
    case readOnly
    case diskFull
    case permissionDenied
    /// `.fotossd/volume.json` exists but cannot be parsed.
    case markerCorrupted
    /// `.fotossd/volume.json` was written by a newer FotoSSD.
    case markerUnsupportedVersion(Int)
    /// The saved destination's folder has no `volume.json`, or one with a different id.
    case markerMismatch
    /// Write test: the bytes read back differ from the bytes written.
    case verifyMismatch
    case bookmarkCreateFailed
    case database
    /// Any other I/O error, with its errno (or Cocoa error code).
    case io(code: Int)

    var problem: String {
        switch self {
        case .accessDenied:
            return "iOS no dio permiso para usar la carpeta."
        case .notReachable:
            return "No se encuentra la carpeta del SSD. Puede que esté desconectado."
        case .notExternal:
            return "Esta carpeta está en el iPhone o en la nube, no en un disco externo."
        case .readOnly:
            return "El disco está en modo de solo lectura. iOS no puede escribir en discos NTFS."
        case .diskFull:
            return "El disco está lleno."
        case .permissionDenied:
            return "No hay permiso para escribir en esta carpeta."
        case .markerCorrupted:
            return "La carpeta .fotossd de este disco está dañada: no se puede leer volume.json."
        case .markerUnsupportedVersion(let version):
            return "Este disco lo preparó una versión más nueva de FotoSSD (formato \(version))."
        case .markerMismatch:
            return "La carpeta encontrada no corresponde al destino guardado."
        case .verifyMismatch:
            return "La prueba de escritura falló: lo leído del disco no coincide con lo escrito."
        case .bookmarkCreateFailed:
            return "No se pudo guardar el acceso a la carpeta."
        case .database:
            return "No se pudo guardar el destino en la base de datos de la app."
        case .io(let code):
            return "Error de lectura o escritura en el disco (código \(code))."
        }
    }

    var suggestion: String {
        switch self {
        case .accessDenied:
            return "Elige la carpeta de nuevo. Si sigue fallando, revisa Ajustes → Privacidad y seguridad → Archivos y carpetas."
        case .notReachable:
            return "Conecta el SSD con el cable USB-C y toca «Comprobar de nuevo»."
        case .notExternal:
            return "Conecta el SSD y elige una carpeta dentro de él."
        case .readOnly:
            return "Formatea el SSD en exFAT desde Windows (o usa otro disco) y elige la carpeta de nuevo."
        case .diskFull:
            return "Libera espacio en el SSD desde el PC y elige la carpeta de nuevo."
        case .permissionDenied:
            return "Elige otra carpeta del SSD, por ejemplo la raíz del disco."
        case .markerCorrupted:
            return "Elige otra carpeta o revisa .fotossd/volume.json en el PC. FotoSSD no lo modifica."
        case .markerUnsupportedVersion:
            return "Instala la versión más reciente de FotoSSD o elige otra carpeta."
        case .markerMismatch:
            return "Toca «Elegir carpeta» y selecciona de nuevo la carpeta del SSD."
        case .verifyMismatch:
            return "Prueba con otro cable o puerto, revisa el disco en el PC y vuelve a elegir la carpeta."
        case .bookmarkCreateFailed:
            return "Elige la carpeta de nuevo."
        case .database:
            return "Cierra y vuelve a abrir FotoSSD. Si se repite, envía el log (Archivos → En mi iPhone → FotoSSD → logs)."
        case .io:
            return "Desconecta y vuelve a conectar el SSD y toca «Comprobar de nuevo». Si se repite, envía el log."
        }
    }

    var recovery: DestinationRecovery {
        switch self {
        case .notReachable, .io:
            return .recheck
        case .accessDenied, .notExternal, .readOnly, .diskFull, .permissionDenied, .markerCorrupted,
             .markerUnsupportedVersion, .markerMismatch, .verifyMismatch, .bookmarkCreateFailed, .database:
            return .chooseFolder
        }
    }

    /// Spanish label for the recovery button.
    var recoveryActionTitle: String {
        switch recovery {
        case .chooseFolder: return "Elegir carpeta"
        case .recheck: return "Comprobar de nuevo"
        }
    }

    // MARK: - Mapping

    /// Maps any error thrown by the destination code to a `DestinationError`.
    static func from(_ error: Error) -> DestinationError {
        if let error = error as? DestinationError { return error }
        if let error = error as? FileIOError { return fromErrno(error.code) }
        if let error = error as? POSIXError { return fromErrno(error.code.rawValue) }

        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return fromErrno(Int32(truncatingIfNeeded: nsError.code))
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain {
            return fromErrno(Int32(truncatingIfNeeded: underlying.code))
        }
        if nsError.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: nsError.code) {
            case .fileWriteVolumeReadOnly:
                return .readOnly
            case .fileWriteOutOfSpace:
                return .diskFull
            case .fileWriteNoPermission, .fileReadNoPermission:
                return .permissionDenied
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return .notReachable
            default:
                break
            }
        }
        return .io(code: nsError.code)
    }

    static func fromErrno(_ code: Int32) -> DestinationError {
        switch code {
        case EROFS:
            return .readOnly
        case ENOSPC, EDQUOT:
            return .diskFull
        case EACCES, EPERM:
            return .permissionDenied
        case ENOENT, ENXIO, ENODEV, ENOTDIR:
            return .notReachable
        default:
            return .io(code: Int(code))
        }
    }
}
