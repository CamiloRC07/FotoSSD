import Foundation
import Testing
@testable import FotoSSD

struct SmokeTests {
    @Test func executionModeLabelsAreSpanish() {
        #expect(ExecutionMode.continuedProcessing.label == "segundo plano disponible (iOS 26)")
        #expect(ExecutionMode.foreground.label == "solo app abierta")
    }

    @Test func executionModeMatchesOSVersion() {
        if #available(iOS 26, *) {
            #expect(ExecutionMode.current == .continuedProcessing)
        } else {
            #expect(ExecutionMode.current == .foreground)
        }
    }

    @Test func osVersionFormatting() {
        let noPatch = OperatingSystemVersion(majorVersion: 18, minorVersion: 6, patchVersion: 0)
        let patch = OperatingSystemVersion(majorVersion: 18, minorVersion: 6, patchVersion: 2)
        #expect(AppInfo.formatOSVersion(noPatch) == "18.6")
        #expect(AppInfo.formatOSVersion(patch) == "18.6.2")
    }

    @Test func sqliteVersionIsReadableThroughGRDB() throws {
        let version = try #require(try DatabaseDiagnostics.sqliteVersion())
        #expect(version.hasPrefix("3."))
    }
}
