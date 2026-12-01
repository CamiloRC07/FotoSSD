import Foundation
import UniformTypeIdentifiers

/// File names on the SSD (spec §5.2): `<fecha>_<hash12>.<ext>`.
enum FileNaming {
    static let noDate = "sin-fecha"
    static let hashPrefixLength = 12

    /// `creationDate` as `yyyy-MM-dd_HHmmss` (en_US_POSIX, Gregorian) in `timeZone`, or `sin-fecha`.
    /// The time zone is the device's current one (spec §5.2, confirmed with the user, §19.4).
    static func dateStamp(_ date: Date?, timeZone: TimeZone) -> String {
        guard let date else { return noDate }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.string(from: date)
    }

    /// `<fecha>_<hash12>`: shared by a photo and its Live Photo video.
    static func baseName(dateStamp: String, sha256: String) -> String {
        "\(dateStamp)_\(sha256.lowercased().prefix(hashPrefixLength))"
    }

    /// `<base>[_<n>].<ext>`; `collisionIndex` (2, 3…) only when the plain name holds other content.
    static func fileName(base: String, collisionIndex: Int? = nil, fileExtension: String) -> String {
        var name = base
        if let collisionIndex {
            name += "_\(collisionIndex)"
        }
        if !fileExtension.isEmpty {
            name += ".\(fileExtension)"
        }
        return name
    }

    /// The extension of `originalFilename`, keeping its case (`.HEIC`, `.JPG`, `.heic`…).
    /// Returns nil if there is none or it is not plain ASCII letters/digits.
    static func originalExtension(_ originalFilename: String) -> String? {
        guard let dot = originalFilename.lastIndex(of: "."), dot != originalFilename.startIndex else { return nil }
        let ext = String(originalFilename[originalFilename.index(after: dot)...])
        guard !ext.isEmpty, ext.count <= 10,
              ext.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        return ext
    }

    /// Extension for a resource: the original's, or (fallback, logged by the caller) the type's
    /// preferred extension in upper case, like the camera's own names. Empty if neither exists.
    static func fileExtension(originalFilename: String, uniformTypeIdentifier: String) -> (ext: String, usedFallback: Bool) {
        if let ext = originalExtension(originalFilename) {
            return (ext, false)
        }
        let fallback = UTType(uniformTypeIdentifier)?.preferredFilenameExtension?.uppercased() ?? ""
        return (fallback, true)
    }
}
