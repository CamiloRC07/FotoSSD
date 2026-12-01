import SwiftUI

/// Cola tab. M3 (decided with the user): a minimal card with the running copy and the paused ones of
/// the active destination, each leading to its album. The full queue (§13) arrives in M4.
struct QueueView: View {
    @Environment(CopyController.self) private var copy
    @Environment(PhotoLibraryController.self) private var photos

    private var pausedJobs: [JobRecord] {
        copy.activeJobs.filter { $0.albumLocalID != copy.runningAlbumID }
    }

    var body: some View {
        NavigationStack {
            List {
                if copy.isRunning, let albumID = copy.runningAlbumID {
                    Section {
                        albumLink(albumID: albumID) {
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                Text(verbatim: "Copiando «\(copy.runningAlbumTitle ?? "")»")
                                    .font(.headline)
                                if let progress = copy.progress {
                                    ProgressView(value: Double(progress.processed), total: Double(max(progress.total, 1)))
                                    Text(verbatim: "\(progress.processed.formatted()) de \(progress.total.formatted()) · \(RunningJobView.speedText(copy.speed))")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.Colors.secondaryText)
                                } else {
                                    Text("Preparando…")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.Colors.secondaryText)
                                }
                            }
                            .padding(.vertical, Theme.Spacing.xs)
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("En curso")
                    }
                }

                if !pausedJobs.isEmpty {
                    Section {
                        ForEach(pausedJobs) { job in
                            albumLink(albumID: job.albumLocalID) {
                                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                    Text(verbatim: job.albumTitle.isEmpty ? AlbumFolderNaming.untitled : job.albumTitle)
                                        .font(.headline)
                                    Text(verbatim: "\(job.processedItems.formatted()) de \(job.totalItems.formatted()) · \((job.pauseReason ?? .interrupted).title)")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.Colors.secondaryText)
                                }
                                .padding(.vertical, Theme.Spacing.xs)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    } header: {
                        Text("En pausa")
                    } footer: {
                        Text("Abre el álbum y toca «Continuar».")
                    }
                }
            }
            .overlay {
                if !copy.isRunning && pausedJobs.isEmpty {
                    ContentUnavailableView(
                        "No hay copias en curso",
                        systemImage: "list.bullet.rectangle",
                        description: Text("Abre un álbum en la pestaña Álbumes y toca «Copiar álbum».")
                    )
                }
            }
            .navigationTitle("Cola")
            .navigationDestination(for: AlbumSummary.self) { album in
                AlbumDetailView(album: album)
            }
            .refreshable {
                await copy.refresh()
            }
        }
    }

    /// A link to the album's detail, or the plain row if the album is no longer in the list.
    @ViewBuilder
    private func albumLink<Content: View>(albumID: String, @ViewBuilder label: () -> Content) -> some View {
        if let album = photos.albums.first(where: { $0.id == albumID }) {
            NavigationLink(value: album) {
                label()
            }
        } else {
            label()
        }
    }
}
