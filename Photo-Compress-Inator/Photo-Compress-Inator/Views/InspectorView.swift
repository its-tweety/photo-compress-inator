import Foundation
import SwiftUI

struct InspectorView: View {
    @Bindable var viewModel: LibraryViewModel
    let thumbnailService: any ThumbnailProviding
    let albumResolver: any AlbumResolving

    @State private var albums: [ResolvedAlbum] = []
    @State private var isLoadingAlbums = false

    var body: some View {
        Group {
            if viewModel.selectedAssetIDs.isEmpty {
                ContentUnavailableView(
                    "Nessuna selezione",
                    systemImage: "sidebar.right",
                    description: Text("Seleziona un elemento dalla tabella per visualizzare anteprima, dettagli e album.")
                )
            } else if let asset = viewModel.inspectedAsset {
                singleAssetView(asset)
            } else {
                multiSelectionView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Singolo asset

    private func singleAssetView(_ asset: ScannedAsset) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                previewSection(asset)
                headerAndSelectionSection(asset)
                Divider()
                technicalDetailsSection(asset)
                Divider()
                albumsSection(asset)
            }
            .padding(14)
        }
        .task(id: asset.id) {
            albums = []
            isLoadingAlbums = true
            let resolved = await albumResolver.resolveAlbums(forAssetID: asset.id)
            guard !Task.isCancelled else { return }
            albums = resolved
            isLoadingAlbums = false
        }
    }

    private func previewSection(_ asset: ScannedAsset) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AssetThumbnailView(
                assetID: asset.id,
                category: asset.category,
                quality: .inspectorPreview,
                thumbnailService: thumbnailService,
                contentMode: .fit
            )
            .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 220)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            if !asset.isLocallyAvailable {
                Label("Originale su iCloud (anteprima da cache locale)", systemImage: "icloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func headerAndSelectionSection(_ asset: ScannedAsset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(asset.filename)
                .font(.headline)
                .textSelection(.enabled)
                .lineLimit(3)

            HStack(spacing: 6) {
                InspectorBadge(
                    title: asset.isLocallyAvailable ? "Locale" : "iCloud",
                    systemImage: asset.isLocallyAvailable ? "internaldrive" : "icloud",
                    tint: asset.isLocallyAvailable ? .secondary : .blue
                )

                if asset.isEdited {
                    InspectorBadge(title: "Modificato", systemImage: "slider.horizontal.3", tint: .orange)
                }

                if asset.isSlowMo {
                    InspectorBadge(title: "Slo-Mo", systemImage: "slowmo", tint: .purple)
                }

                if asset.isFavorite {
                    InspectorBadge(title: "Preferito", systemImage: "star.fill", tint: .yellow)
                }
            }

            if asset.isExcludedInV1 {
                exclusionNotice(for: asset)
            } else {
                Toggle(
                    "Includi nella compressione",
                    isOn: Binding(
                        get: { viewModel.isChecked(asset.id) },
                        set: { viewModel.setChecked($0, for: asset) }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.callout.weight(.medium))
            }
        }
    }

    private func exclusionNotice(for asset: ScannedAsset) -> some View {
        let tint: Color = asset.isSlowMo ? .purple : .orange
        let reason: String = {
            if asset.isEdited && asset.isSlowMo {
                return "Elemento modificato non distruttivamente e Slo-Mo: escluso automaticamente in v1."
            } else if asset.isEdited {
                return "Elemento con modifiche non distruttive in Apple Foto: escluso automaticamente in v1 per preservare le regolazioni."
            } else {
                return "Video Slo-Mo ad alto frame rate: escluso automaticamente in v1."
            }
        }()

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
                .font(.callout)
            Text(reason)
                .font(.caption)
                .foregroundStyle(.primary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private func technicalDetailsSection(_ asset: ScannedAsset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dettagli tecnici")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                detailRow("Categoria", value: asset.category.title)
                detailRow("Dimensione", value: formattedSize(for: asset))
                detailRow("Data di scatto", value: asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                detailRow("Risoluzione", value: asset.resolutionLabel)
                if let duration = asset.formattedDuration {
                    detailRow("Durata", value: duration)
                }
                detailRow("Preferito", value: asset.isFavorite ? "Sì" : "No")
            }
            .font(.callout)
        }
    }

    private func detailRow(_ label: String, value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.leading)
            Text(value)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .gridColumnAlignment(.trailing)
        }
    }

    private func albumsSection(_ asset: ScannedAsset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Album di appartenenza")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if isLoadingAlbums {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if isLoadingAlbums && albums.isEmpty {
                Text("Ricerca album in corso…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if albums.isEmpty {
                Text("Nessun album utente")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(albums) { album in
                        HStack(spacing: 8) {
                            Image(systemName: album.isEditable ? "rectangle.stack" : "person.2")
                                .foregroundStyle(album.isEditable ? Color.accentColor : Color.secondary)
                                .frame(width: 16)

                            Text(album.title)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer()

                            Text(album.isEditable ? "Verrà preservato" : "Solo lettura")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(album.isEditable ? .green : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (album.isEditable ? Color.green : Color.secondary).opacity(0.12),
                                    in: Capsule()
                                )
                        }
                    }

                    if albums.contains(where: { !$0.isEditable }) {
                        Text("Gli album condivisi o di sola lettura non vengono modificati durante la sostituzione.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
            }
        }
    }

    // MARK: - Selezione multipla

    private var multiSelectionView: some View {
        let highlighted = viewModel.highlightedAssets
        let eligible = highlighted.filter { !$0.isExcludedInV1 }
        let excludedCount = highlighted.count - eligible.count
        let totalBytes = highlighted.reduce(Int64(0)) { $0 + $1.estimatedFileSize }
        let formattedTotal = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)

        return VStack(alignment: .leading, spacing: 16) {
            Label("\(highlighted.count.formatted()) elementi evidenziati", systemImage: "square.stack.3d.up")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                detailRow("Peso totale", value: formattedTotal)
                detailRow("Idonei", value: eligible.count.formatted())
                detailRow("Esclusi v1", value: excludedCount.formatted())
            }
            .font(.callout)

            Divider()

            VStack(spacing: 8) {
                Button("Spunta idonei selezionati (\(eligible.count))") {
                    viewModel.checkEligible(assets: eligible)
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
                .disabled(eligible.isEmpty)

                Button("Rimuovi spunta dai selezionati") {
                    viewModel.uncheck(assets: highlighted)
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .disabled(highlighted.allSatisfy { !viewModel.isChecked($0.id) })
            }

            Spacer()
        }
        .padding(16)
    }

    private func formattedSize(for asset: ScannedAsset) -> String {
        let formatted = ByteCountFormatter.string(fromByteCount: asset.estimatedFileSize, countStyle: .file)
        return asset.isSizeEstimated ? "~\(formatted)" : formatted
    }
}

private struct InspectorBadge: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
    }
}
