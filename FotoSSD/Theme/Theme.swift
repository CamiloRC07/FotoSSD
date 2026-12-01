import SwiftUI

/// Design tokens (spec §13.2). They will map 1:1 to the user's CSS variables
/// (`--color-*`, `--space-*`, `--radius-*`, `--font-*`) once the CSS arrives; until then they
/// use system values so views do not need to change.
enum Theme {
    enum Colors {
        static let success = Color.green
        static let warning = Color.orange
        static let danger = Color.red
        static let secondaryText = Color.secondary
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
    }

    enum Radius {
        static let m: CGFloat = 10
    }
}

/// Byte counts for display, e.g. "412 GB" (decimal units, as in the iOS Files app).
enum ByteFormat {
    static func string(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
