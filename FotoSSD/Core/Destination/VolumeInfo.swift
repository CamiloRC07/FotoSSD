import Foundation

/// File system format of the destination volume, as far as iOS tells us.
enum VolumeFormat: Equatable, Sendable {
    case exFAT
    /// Positively identified and not exFAT (label for display, e.g. "APFS").
    case other(String)
    /// iOS did not report a recognizable type; the raw value (if any) is kept for display and logs.
    case unknown(String?)

    /// `typeName` comes from `volumeTypeNameKey` (iOS 16.4+, verified in Apple's docs);
    /// `formatDescription` from `volumeLocalizedFormatDescriptionKey`. Apple does not document
    /// the possible values, so unrecognized ones are `.unknown` (no warning shown).
    static func classify(typeName: String?, formatDescription: String?) -> VolumeFormat {
        let type = typeName?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let description = formatDescription?.lowercased() ?? ""

        if type == "exfat" || description.contains("exfat") {
            return .exFAT
        }
        switch type {
        case "apfs": return .other("APFS")
        case "hfs": return .other("HFS+ (Mac OS Plus)")
        case "msdos": return .other("FAT32 (MS-DOS)")
        case "ntfs": return .other("NTFS")
        default: break
        }
        if let formatDescription, !formatDescription.isEmpty {
            let knownFragments = ["apfs", "mac os", "hfs", "ms-dos", "fat", "ntfs"]
            if knownFragments.contains(where: { description.contains($0) }) {
                return .other(formatDescription)
            }
        }
        let raw = [typeName, formatDescription]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        return .unknown(raw.isEmpty ? nil : raw)
    }

    /// Spanish label for the "Tipo" row.
    var label: String {
        switch self {
        case .exFAT: return "exFAT"
        case .other(let name): return name
        case .unknown(let raw):
            if let raw { return "No se pudo determinar (\(raw))" }
            return "No se pudo determinar"
        }
    }

    /// Spec §10: warn when the volume is not exFAT. Only shown when the type is known.
    var showsWindowsWarning: Bool {
        if case .other = self { return true }
        return false
    }

    static let windowsWarning = "Windows no podrá leer este disco sin software extra."
}

/// What the destination volume looks like right now.
struct VolumeInfo: Equatable, Sendable {
    let name: String
    let totalBytes: Int64?
    let availableBytes: Int64?
    let format: VolumeFormat
    /// Path of the chosen folder relative to the volume root ("/" for the root itself).
    let folderPath: String
    /// Raw resource values, for the log only.
    let diagnostics: String

    static func read(at folder: URL) throws -> VolumeInfo {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeLocalizedNameKey, .volumeURLKey,
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            .volumeTypeNameKey, .volumeLocalizedFormatDescriptionKey,
            .volumeIsReadOnlyKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
            .volumeIsLocalKey, .volumeIsRootFileSystemKey,
        ]
        let values = try folder.resourceValues(forKeys: keys)

        let name = values.volumeLocalizedName ?? values.volumeName ?? folder.lastPathComponent
        let total = values.volumeTotalCapacity.map { Int64($0) }
        let available = Self.availableBytes(
            important: values.volumeAvailableCapacityForImportantUsage,
            plain: values.volumeAvailableCapacity.map { Int64($0) }
        )
        let format = VolumeFormat.classify(
            typeName: values.volumeTypeName,
            formatDescription: values.volumeLocalizedFormatDescription
        )

        let diagnostics = [
            "name=\(name)",
            "type=\(values.volumeTypeName ?? "nil")",
            "format=\(values.volumeLocalizedFormatDescription ?? "nil")",
            "total=\(Self.describe(total))",
            "available=\(Self.describe(values.volumeAvailableCapacity.map { Int64($0) }))",
            "availableImportant=\(Self.describe(values.volumeAvailableCapacityForImportantUsage))",
            "readOnly=\(Self.describe(values.volumeIsReadOnly))",
            "internal=\(Self.describe(values.volumeIsInternal))",
            "removable=\(Self.describe(values.volumeIsRemovable))",
            "ejectable=\(Self.describe(values.volumeIsEjectable))",
            "local=\(Self.describe(values.volumeIsLocal))",
            "rootFS=\(Self.describe(values.volumeIsRootFileSystem))",
        ].joined(separator: " ")

        return VolumeInfo(
            name: name,
            totalBytes: total,
            availableBytes: available,
            format: format,
            folderPath: Self.relativePath(of: folder, volumeRoot: values.volume),
            diagnostics: diagnostics
        )
    }

    /// Free space of the volume holding `url` (spec §7.1 step 1), or nil if iOS does not say.
    static func availableBytes(at url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        var fresh = url
        fresh.removeAllCachedResourceValues()  // read the current value, not one cached in the URL
        guard let values = try? fresh.resourceValues(forKeys: keys) else { return nil }
        return availableBytes(
            important: values.volumeAvailableCapacityForImportantUsage,
            plain: values.volumeAvailableCapacity.map { Int64($0) }
        )
    }

    /// Spec §7.1: `volumeAvailableCapacityForImportantUsageKey` or `volumeAvailableCapacityKey`.
    /// The "important usage" value can be 0 or missing for external volumes, so fall back.
    static func availableBytes(important: Int64?, plain: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        return plain ?? important
    }

    static func relativePath(of folder: URL, volumeRoot: URL?) -> String {
        guard let volumeRoot else { return "/" + folder.lastPathComponent }
        let rootComponents = volumeRoot.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let folderComponents = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard folderComponents.starts(with: rootComponents) else { return "/" + folder.lastPathComponent }
        let rest = folderComponents.dropFirst(rootComponents.count)
        return "/" + rest.joined(separator: "/")
    }

    private static func describe<T>(_ value: T?) -> String {
        value.map { "\($0)" } ?? "nil"
    }
}

/// Whether a folder lives on an external disk (decided with the user: reject non-external folders,
/// accept and log when it cannot be determined).
enum VolumeLocality: Equatable, Sendable {
    case external
    /// Same volume as the app's own container: "On My iPhone", iCloud Drive, other file providers.
    case internalStorage
    case undetermined(String)

    /// Compares the folder's volume with the volume of the app's container (`volumeIdentifierKey`,
    /// available since iOS 5 per Apple's docs; identifiers are compared with `isEqual`).
    static func detect(folder: URL, appContainer: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> VolumeLocality {
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey, .volumeTotalCapacityKey]
        let folderValues = try? folder.resourceValues(forKeys: keys)
        let appValues = try? appContainer.resourceValues(forKeys: keys)
        return classify(
            folderID: folderValues?.volumeIdentifier,
            folderCapacity: folderValues?.volumeTotalCapacity,
            appID: appValues?.volumeIdentifier,
            appCapacity: appValues?.volumeTotalCapacity
        )
    }

    static func classify(
        folderID: (any NSObjectProtocol)?,
        folderCapacity: Int?,
        appID: (any NSObjectProtocol)?,
        appCapacity: Int?
    ) -> VolumeLocality {
        guard let folderID, let appID else {
            return .undetermined("volumeIdentifier unavailable (folder: \(folderID != nil), app: \(appID != nil))")
        }
        guard folderID.isEqual(appID) else {
            return .external
        }
        // Same identifier but clearly different volumes: do not trust it (accept and log).
        if let folderCapacity, let appCapacity, folderCapacity != appCapacity {
            return .undetermined("same volumeIdentifier but different capacity (\(folderCapacity) vs \(appCapacity))")
        }
        return .internalStorage
    }
}
