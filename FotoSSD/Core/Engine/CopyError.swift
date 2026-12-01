import Foundation

/// What the user can do about a copy error (spec §13.1: every error has a concrete action).
enum CopyRecovery: Equatable, Sendable {
    case retry
    case recheckDestination
    case chooseFolder
    case openSettings
    /// No button: the suggestion text says what to do.
    case none
}

/// Errors of the single-photo copy, each with a Spanish message and a concrete action.
enum CopyError: Error, Equatable, Sendable {
    case photosNotAuthorized
    case noDestination
    case albumNotFound
    case albumHasNoPhotos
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
            return "La foto ya no está en la fototeca (pudo borrarse mientras se copiaba)."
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
            return "Toca «Reintentar» para copiar la foto más reciente que tenga ahora el álbum."
        case .noOriginalResource:
            return "Prueba con otro álbum y envía el log (Archivos → En mi iPhone → FotoSSD → logs)."
        case .resourceNotLocal:
            return "Prueba con otro álbum. Si la foto debería estar en el iPhone, envía el log."
        case .photoReadFailed:
            return "Toca «Reintentar». Si se repite, reinicia el iPhone y envía el log."
        case .hashMismatch:
            return "Toca «Reintentar». Si se repite, prueba con otro cable o puerto y revisa el disco en el PC."
        case .tooManyNameCollisions:
            return "Revisa la carpeta del álbum en el PC y envía el log."
        case .albumsIndexCorrupted:
            return "Revísalo en el PC (FotoSSD no lo modifica) y envía el log, o elige otra carpeta como destino."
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
        case .assetNotFound, .photoReadFailed, .hashMismatch:
            return .retry
        case .albumNotFound, .albumHasNoPhotos, .noOriginalResource, .resourceNotLocal, .tooManyNameCollisions:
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

    // MARK: - Mapping

    static func from(_ error: Error) -> CopyError {
        if let error = error as? CopyError { return error }
        if let error = error as? PhotoSourceError { return fromPhotoSource(error) }
        if error is AlbumsIndexError { return .albumsIndexCorrupted }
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
