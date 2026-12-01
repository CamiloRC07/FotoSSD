import Foundation

/// How copy jobs can run on this device (spec §9).
enum ExecutionMode: Equatable, Sendable {
    /// iOS 26+: a user-started job may continue in the background via BGContinuedProcessingTask.
    case continuedProcessing
    /// iOS 18–25: the job only advances while the app is in the foreground.
    case foreground

    static var current: ExecutionMode {
        if #available(iOS 26, *) {
            return .continuedProcessing
        }
        return .foreground
    }

    /// User-facing label (Spanish).
    var label: String {
        switch self {
        case .continuedProcessing: return "segundo plano disponible (iOS 26)"
        case .foreground: return "solo app abierta"
        }
    }
}
