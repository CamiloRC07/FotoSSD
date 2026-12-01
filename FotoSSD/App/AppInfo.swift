import Foundation

/// Static facts about the running build and OS, read from the bundle and ProcessInfo.
struct AppInfo: Equatable, Sendable {
    let displayName: String
    let version: String
    let build: String
    let systemVersion: String

    static func current(bundle: Bundle = .main, processInfo: ProcessInfo = .processInfo) -> AppInfo {
        let info = bundle.infoDictionary ?? [:]
        return AppInfo(
            displayName: info["CFBundleDisplayName"] as? String
                ?? info["CFBundleName"] as? String
                ?? "FotoSSD",
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            systemVersion: formatOSVersion(processInfo.operatingSystemVersion)
        )
    }

    /// "18.6" or "18.6.2" (patch omitted when zero).
    static func formatOSVersion(_ v: OperatingSystemVersion) -> String {
        v.patchVersion == 0
            ? "\(v.majorVersion).\(v.minorVersion)"
            : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
