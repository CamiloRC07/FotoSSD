import Foundation
import GRDB

/// What the user can do about a copy error (spec §13.1: every error has a concrete action).
enum CopyRecovery: Equatable, Sendable {
    case retry
    case recheckDestination
    case chooseFolder
    case openSettings
    /// No button: the suggestion text says what to do.
    case none
}

/// How the engine reacts to an error (spec §7.3).
enum CopyErrorClass: Equatable, Sendable {
    /// Pause the job without consuming an attempt (SSD missing, disk full, Photos permission).
    case environment(PauseReason)
    /// Retrying cannot help: the item fails at once (decided with the user).
    case permanent
    /// Retry the item after 1 s, 3 s and 9 s, then mark it failed.
    case transient
    /// The user or the system asked the job to stop: the item goes back to pending.
    case stopped
}

/// Copy errors, each with a Spanish message and a concrete action.
enum CopyError: Error, Equatable, Sendable {
    case photosNotAuthorized
    case noDestination
    case albumNotFound
    case albumHasNoPhotos
    /// The photo was deleted from the library after the job started.
    case assetNotFound
    /// The asset has no `.photo` resource (spec §7.1 step 2: "sin recurso original").
    case noOriginalResource
    /// The original is only in iCloud; FotoSSD never downloads (spec §2).
    case resourceNotLocal
    case photoReadFailed(code: Int)
    /// Spec §7.1 step 5: the bytes read back from the SSD differ from the ones exported.
    case hashMismatch
    case tooManyNameCollisions
    case albumsIndexCorrupted
    /// The album folder's `manifest.csv` cannot be trusted; FotoSSD never modifies it then.
    case manifestCorrupted(folder: String)
    /// The app's own database failed (the copy on the SSD is still consistent).
    case database
    /// The job was asked to stop (not shown as an error).
    case cancelled
    case destination(DestinationError)

    var problem: String {
        switch self {
        case .photosNotAuthorized:
            return "FotoSSD no tiene permiso para leer tus fotos."
        case .noDestination:
            return "No hay un SSD conectado como destino."
        case .albumNotFound:
            return "Este álbum ya no existe en Fotos."
        case .albumHasNoPhotos:
            return "Este álbum no tiene fotos."
        case .assetNotFound:
            return "La foto ya no está en la fototeca (se borró después de iniciar la copia)."
        case .noOriginalResource:
            return "Esta foto no tiene un archivo original que copiar."
        case .resourceNotLocal:
            return "El original de esta foto no está en el iPhone (solo está en iCloud) y FotoSSD no descarga de iCloud."
        case .photoReadFailed(let code):
            return "Fotos no pudo entregar el archivo original (código \(code))."
        case .hashMismatch:
            return "La verificación falló: lo leído del SSD no coincide con lo exportado. No se guardó ningún archivo."
        case .tooManyNameCollisions:
            return "En la carpeta del álbum hay demasiados archivos con el mismo nombre y distinto contenido."
        case .albumsIndexCorrupted:
            return "El archivo .fotossd/albums.csv del SSD está dañado."
        case .manifestCorrupted(let folder):
            return "El archivo manifest.csv de la carpeta «\(folder)» está dañado o fue modificado."
        case .database:
            return "No se pudo guardar el avance en la base de datos de la app."
        case .cancelled:
            return "La copia se detuvo."
        case .destination(let error):
            return error.problem
        }
    }

    var suggestion: String {
        switch self {
        case .photosNotAuthorized:
            return "Abre Ajustes → FotoSSD → Fotos y elige «Acceso total»."
        case .noDestination:
            return "Conecta el SSD y, si hace falta, elige la carpeta en la pestaña Álbumes."
        case .albumNotFound:
            return "Vuelve a la lista de álbumes y desliza hacia abajo para actualizarla."
        case .albumHasNoPhotos:
            return "Vuelve a la lista y elige otro álbum."
        case .assetNotFound:
            return "No hay nada que hacer: si la borraste a propósito, ignora este fallo."
        case .noOriginalResource:
            return "Envía el log (Archivos → En mi iPhone → FotoSSD → logs) para revisarlo."
        case .resourceNotLocal:
            return "Si la foto debería estar en el iPhone, envía el log (Archivos → En mi iPhone → FotoSSD → logs)."
        case .photoReadFailed:
            return "Toca «Reintentar fallidos». Si se repite, reinicia el iPhone y envía el log."
        case .hashMismatch:
            return "Toca «Reintentar fallidos». Si se repite, prueba con otro cable o puerto y revisa el disco en el PC."
        case .tooManyNameCollisions:
            return "Revisa la carpeta del álbum en el PC y envía el log."
        case .albumsIndexCorrupted:
            return "Revísalo en el PC (FotoSSD no lo modifica) y envía el log, o elige otra carpeta como destino."
        case .manifestCorrupted:
            return "Revísalo en el PC (FotoSSD no lo modifica; si lo guardaste desde Excel, recupera la versión original) y envía el log."
        case .database:
            return "Cierra y vuelve a abrir FotoSSD y toca «Continuar». Si se repite, envía el log."
        case .cancelled:
            return "Toca «Continuar» para seguir."
        case .destination(let error):
            return error.suggestion
        }
    }

    var recovery: CopyRecovery {
        switch self {
        case .photosNotAuthorized:
            return .openSettings
        case .noDestination:
            return .recheckDestination
        case .photoReadFailed, .hashMismatch:
            return .retry
        case .albumNotFound, .albumHasNoPhotos, .assetNotFound, .noOriginalResource, .resourceNotLocal,
             .tooManyNameCollisions, .manifestCorrupted, .database, .cancelled:
            return .none
        case .albumsIndexCorrupted:
            return .chooseFolder
        case .destination(let error):
            switch error.recovery {
            case .recheck: return .recheckDestination
            case .chooseFolder: return .chooseFolder
            }
        }
    }

    var recoveryActionTitle: String? {
        switch recovery {
        case .retry: return "Reintentar"
        case .recheckDestination: return "Comprobar el SSD"
        case .chooseFolder: return "Elegir carpeta"
        case .openSettings: return "Abrir Ajustes"
        case .none: return nil
        }
    }

    /// Spec §7.3: item errors are retried (or fail at once when retrying cannot help); environment
    /// errors pause the job without consuming attempts.
    var classification: CopyErrorClass {
        switch self {
        case .photosNotAuthorized:
            return .environment(.photosPermission)
        case .noDestination:
            return .environment(.destinationMissing)
        case .destination(let error):
            switch error {
            case .notReachable, .accessDenied, .markerMismatch:
                return .environment(.destinationMissing)
            case .diskFull:
                return .environment(.diskFull)
            case .notExternal, .readOnly, .permissionDenied, .markerCorrupted, .markerUnsupportedVersion,
                 .verifyMismatch, .bookmarkCreateFailed, .database, .io:
                return .transient
            }
        case .assetNotFound, .noOriginalResource, .resourceNotLocal:
            return .permanent
        case .cancelled:
            return .stopped
        case .photoReadFailed, .hashMismatch, .tooManyNameCollisions, .albumNotFound, .albumHasNoPhotos,
             .albumsIndexCorrupted, .manifestCorrupted, .database:
            return .transient
        }
    }

    // MARK: - Mapping

    static func from(_ error: Error) -> CopyError {
        if let error = error as? CopyError { return error }
        if error is CancellationError { return .cancelled }
        if let error = error as? PhotoSourceError { return fromPhotoSource(error) }
        if error is AlbumsIndexError { return .albumsIndexCorrupted }
        if let manifestError = error as? ManifestError, case .corrupted(let folder, _) = manifestError {
            return .manifestCorrupted(folder: folder)
        }
        if error is DatabaseError || error is JobRepositoryError { return .database }
        return .destination(DestinationError.from(error))
    }

    static func fromPhotoSource(_ error: PhotoSourceError) -> CopyError {
        switch error {
        case .notAuthorized: return .photosNotAuthorized
        case .albumNotFound: return .albumNotFound
        case .assetNotFound: return .assetNotFound
        case .resourceNotFound: return .noOriginalResource
        case .notLocal: return .resourceNotLocal
        case .readFailed(_, let code): return .photoReadFailed(code: code)
        }
    }
}
