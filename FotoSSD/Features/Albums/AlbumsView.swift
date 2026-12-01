import SwiftUI

/// Álbumes tab (spec §13): destination card, photo permission and the album list with search.
/// "X de Y ya en este SSD" in the list and "Agregar a la cola" come in M4 (M3 shows X de Y in the detail).
struct AlbumsView: View {
    @Environment(DestinationController.self) private var destination
    @Environment(PhotoLibraryController.self) private var photos
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DestinationCard()
                } header: {
                    Text("Destino")
                }

                PhotoAccessSection()

                if photos.authorization.canRead {
                    albumSection
                }
            }
            .navigationTitle("Álbumes")
            .searchable(text: $searchText, prompt: "Buscar álbum")
            .refreshable {
                await destination.recheck()
                await photos.reload()
            }
            .navigationDestination(for: AlbumSummary.self) { album in
                AlbumDetailView(album: album)
            }
        }
    }

    private var filteredAlbums: [AlbumSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return photos.albums }
        return photos.albums.filter { $0.title.localizedStandardContains(query) }
    }

    @ViewBuilder
    private var albumSection: some View {
        Section {
            switch photos.listState {
            case .idle, .loading:
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView()
                    Text("Cargando álbumes…")
                        .foregroundStyle(Theme.Colors.secondaryText)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text(verbatim: message)
                    Text("Desliza hacia abajo o toca «Reintentar». Si se repite, envía el log (Archivos → En mi iPhone → FotoSSD → logs).")
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.secondaryText)
                    Button("Reintentar") {
                        Task { await photos.reload() }
                    }
                    .buttonStyle(.bordered)
                }
            case .loaded:
                if photos.albums.isEmpty {
                    Text(photos.authorization == .limited
                         ? "No hay álbumes con fotos autorizadas. Toca «Elegir más fotos»."
                         : "No hay álbumes con fotos.")
                        .foregroundStyle(Theme.Colors.secondaryText)
                } else if filteredAlbums.isEmpty {
                    Text(verbatim: "Ningún álbum coincide con «\(searchText)».")
                        .foregroundStyle(Theme.Colors.secondaryText)
                } else {
                    ForEach(filteredAlbums) { album in
                        NavigationLink(value: album) {
                            AlbumRow(album: album)
                        }
                    }
                }
            }
        } header: {
            Text("Álbumes")
        }
    }
}

private struct AlbumRow: View {
    let album: AlbumSummary

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: album.title.isEmpty ? AlbumFolderNaming.untitled : album.title)
                Text(verbatim: PhotoCountText.string(album.photoCount))
                    .font(.subheadline)
                    .foregroundStyle(Theme.Colors.secondaryText)
            }
        } icon: {
            Image(systemName: icon)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch album.kind {
        case .allPhotos: return "photo.on.rectangle.angled"
        case .smart: return "gearshape"
        case .user: return "rectangle.stack"
        }
    }
}

/// "1 foto", "1.234 fotos".
enum PhotoCountText {
    static func string(_ count: Int) -> String {
        let number = count.formatted()
        return count == 1 ? "1 foto" : "\(number) fotos"
    }
}
