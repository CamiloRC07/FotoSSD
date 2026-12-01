import Photos
import PhotosUI
import SwiftUI
import UIKit

/// Permission states of the Álbumes tab (spec §11; decided with the user: a screen with a button,
/// and with limited access a notice with "Elegir más fotos" and "Abrir Ajustes").
struct PhotoAccessSection: View {
    @Environment(PhotoLibraryController.self) private var photos
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch photos.authorization {
        case .notDetermined:
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    Label("Acceso a Fotos", systemImage: "photo.on.rectangle")
                        .font(.headline)
                    Text("FotoSSD necesita leer tus fotos para copiarlas a tu disco externo. Nunca modifica ni borra tu fototeca.")
                        .font(.subheadline)
                    Button {
                        Task { await photos.requestAccess() }
                    } label: {
                        Label("Permitir acceso a Fotos", systemImage: "checkmark.shield")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(photos.isRequestingAccess)
                }
                .padding(.vertical, Theme.Spacing.xs)
            }

        case .denied:
            blockedSection(
                problem: "FotoSSD no tiene permiso para ver tus fotos.",
                suggestion: "Ábrelo en Ajustes → FotoSSD → Fotos y elige «Acceso total»."
            )

        case .restricted:
            blockedSection(
                problem: "El acceso a Fotos está restringido en este iPhone (Tiempo en pantalla o un perfil de gestión).",
                suggestion: "Revisa Ajustes → Tiempo en pantalla → Restricciones de contenido y privacidad → Fotos."
            )

        case .limited:
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Label {
                        Text("Solo se ven las fotos que autorizaste.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.Colors.warning)
                    }
                    .font(.subheadline.weight(.semibold))
                    Text("Para copiar toda tu fototeca, da acceso total en Ajustes.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.secondaryText)
                    HStack(spacing: Theme.Spacing.s) {
                        Button("Elegir más fotos") {
                            let photos = self.photos
                            LimitedLibraryPicker.present {
                                Task { @MainActor in await photos.reload() }
                            }
                        }
                        .buttonStyle(.bordered)
                        Button("Abrir Ajustes") {
                            openSettings()
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(minHeight: 44)
                }
                .padding(.vertical, Theme.Spacing.xs)
            }

        case .authorized:
            EmptyView()
        }
    }

    private func blockedSection(problem: String, suggestion: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Label(problem, systemImage: "lock.fill")
                    .font(.subheadline.weight(.semibold))
                Text(suggestion)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.secondaryText)
                Button("Abrir Ajustes") {
                    openSettings()
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
            }
            .padding(.vertical, Theme.Spacing.xs)
        }
    }

    private func openSettings() {
        Log.ui.info("Opening Settings for photo access")
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }
}

/// The system picker that widens a limited selection (`presentLimitedLibraryPicker`, PhotosUI, iOS 15+ with
/// completion handler; verified in Apple's docs).
enum LimitedLibraryPicker {
    @MainActor
    static func present(onDone: @escaping @Sendable () -> Void) {
        guard let controller = topViewController() else {
            Log.ui.warning("Limited library picker: no view controller to present from")
            return
        }
        Log.photos.info("Presenting the limited library picker")
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { identifiers in
            Log.photos.info("Limited library picker closed: \(identifiers.count) newly selected")
            onDone()
        }
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var controller = scene?.keyWindow?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
}
