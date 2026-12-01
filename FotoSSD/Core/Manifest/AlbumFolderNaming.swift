import Foundation

/// Album folder names on the SSD (spec §5.1), safe for exFAT and Windows.
enum AlbumFolderNaming {
    static let maxLength = 100
    /// Used when nothing is left of the title (empty, or only dots and spaces).
    static let untitled = "Sin título"

    private static let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
    private static let reservedNames: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for digit in 1...9 {
            names.insert("COM\(digit)")
            names.insert("LPT\(digit)")
        }
        return names
    }()

    /// Spec §5.1: forbidden and control characters → `_`; at most ~100 characters; no trailing dots or
    /// spaces (iOS stores a trailing space on exFAT as U+F028, which Windows cannot open); Windows
    /// reserved names get `_`. The result is in Unicode NFC.
    static func sanitize(_ title: String) -> String {
        var name = String(title.precomposedStringWithCanonicalMapping.map { character -> Character in
            if forbidden.contains(character) { return "_" }
            if character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { return "_" }
            return character
        })

        if name.count > maxLength {
            name = String(name.prefix(maxLength))
        }
        name = trimTrailingDotsAndSpaces(name)
        if name.isEmpty {
            name = untitled
        }
        return avoidReservedName(name)
    }

    /// The first of `base`, `base (2)`, `base (3)`… not in `taken`. Comparison ignores case and
    /// Unicode normalization (exFAT and Windows are case-insensitive).
    static func uniqueName(_ base: String, taken: Set<String>) -> String {
        let takenKeys = Set(taken.map(comparisonKey))
        if !takenKeys.contains(comparisonKey(base)) { return base }
        var index = 2
        while true {
            let candidate = "\(base) (\(index))"
            if !takenKeys.contains(comparisonKey(candidate)) { return candidate }
            index += 1
        }
    }

    /// How the file system compares names: case-insensitive, normalization-insensitive.
    static func comparisonKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func trimTrailingDotsAndSpaces(_ name: String) -> String {
        var result = name
        while let last = result.last, last == "." || last == " " {
            result.removeLast()
        }
        return result
    }

    /// `CON` → `CON_`, `nul.txt` → `nul_.txt` (Windows reserves the name before the first dot too).
    private static func avoidReservedName(_ name: String) -> String {
        var stem: String
        if let dot = name.firstIndex(of: ".") {
            stem = String(name[..<dot])
        } else {
            stem = name
        }
        while stem.hasSuffix(" ") {
            stem.removeLast()
        }
        guard reservedNames.contains(stem.uppercased()) else { return name }
        var result = name
        result.insert("_", at: result.index(result.startIndex, offsetBy: stem.count))
        return result
    }
}
