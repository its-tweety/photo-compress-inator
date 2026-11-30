import Foundation
import SwiftUI

struct MediaBrowserView: View {
    @Bindable var viewModel: LibraryViewModel
    let thumbnailService: any ThumbnailProviding
    @Binding var isInspectorPresented: Bool

    init(
        viewModel: LibraryViewModel,
        thumbnailService: any ThumbnailProviding = ThumbnailService(),
        isInspectorPresented: Binding<Bool> = .constant(true)
    ) {
        self.viewModel = viewModel
        self.thumbnailService = thumbnailService
        self._isInspectorPresented = isInspectorPresented
    }

    private var activeCategory: MediaCategory {
        viewModel.selectedCategory ?? .photos
    }

    private var activeSummary: CategorySummary {
        viewModel.summary(for: activeCategory)
    }

    private var preheatIDs: [String] {
        Array(viewModel.displayedAssets.prefix(35).map(\.id))
    }

    var body: some View {
        Group {
            if viewModel.displayedAssets.isEmpty {
                emptyStateView
            } else {
                assetTable
            }
        }
        .navigationTitle(activeCategory.title)
        .navigationSubtitle(subtitleText)
        .searchable(text: $viewModel.searchText, prompt: "Filtra per nome file")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle("Nascondi esclusi", isOn: $viewModel.hideExcludedAssets)
                    .toggleStyle(.checkbox)

                Menu("Selezione") {
                    Button("Seleziona idonei visibili") {
                        viewModel.checkAllVisibleEligible()
                    }
                    .disabled(viewModel.displayedAssets.allSatisfy(\.isExcludedInV1))

                    Button("Deseleziona categoria") {
                        viewModel.uncheckAllInCurrentCategory()
                    }
                    .disabled(viewModel.checkedCount(for: activeCategory) == 0)

                    Divider()

                    Button("Azzera tutte le spunte") {
                        viewModel.clearAllChecked()
                    }
                    .disabled(viewModel.checkedAssetIDs.isEmpty)
                }

                Button("Rivedi selezione (\(viewModel.checkedAssetIDs.count))") {
                    viewModel.openManualReview()
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.checkedAssetIDs.isEmpty)

                if viewModel.isScanning {
                    Button("Annulla") {
                        viewModel.cancelScan()
                    }
                } else {
                    Button("Riscansiona") {
                        viewModel.startScan()
                    }
                }

                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help(isInspectorPresented ? "Nascondi Inspector" : "Mostra Inspector")
            }
        }
        .task(id: preheatIDs) {
            guard !preheatIDs.isEmpty else { return }
            await thumbnailService.preheat(assetIDs: preheatIDs, quality: .tableRow)
        }
    }

    private var assetTable: some View {
        Table(viewModel.displayedAssets, selection: $viewModel.selectedAssetIDs, sortOrder: $viewModel.sortOrder) {
            TableColumn("") { asset in
                Toggle(
                    "",
                    isOn: Binding(
                        get: { viewModel.isChecked(asset.id) },
                        set: { viewModel.setChecked($0, for: asset) }
                    )
                )
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(asset.isExcludedInV1)
                .help(asset.isExcludedInV1 ? "Escluso in v1 (Modificato o Slo-Mo)" : "Includi nella compressione")
            }
            .width(min: 28, ideal: 32, max: 36)

            TableColumn("Nome", value: \.filename) { asset in
                HStack(spacing: 8) {
                    AssetThumbnailView(
                        assetID: asset.id,
                        category: asset.category,
                        quality: .tableRow,
                        thumbnailService: thumbnailService,
                        contentMode: .fill
                    )
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 5))

                    Text(asset.filename)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(asset.isExcludedInV1 ? .secondary : .primary)

                    if asset.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .help("Preferito")
                    }
                }
            }
            .width(min: 210, ideal: 290)

            TableColumn("Dimensione", value: \.estimatedFileSize) { asset in
                Text(formattedSize(for: asset))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(asset.isExcludedInV1 ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(asset.isSizeEstimated ? "Dimensione stimata da risoluzione/durata" : "")
            }
            .width(min: 95, ideal: 115)

            TableColumn("Data", value: \.sortableCreationDate) { asset in
                Text(asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                    .foregroundStyle(asset.isExcludedInV1 ? .secondary : .primary)
            }
            .width(min: 130, ideal: 165)

            TableColumn("Dettagli", value: \.pixelWidth) { asset in
                Text(detailsText(for: asset))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .width(min: 120, ideal: 155)

            TableColumn("Stato", value: \.statusSortRank) { asset in
                HStack(spacing: 6) {
                    if asset.isLocallyAvailable {
                        StatusBadge(title: "Locale", systemImage: "internaldrive", tint: .secondary)
                    } else {
                        StatusBadge(title: "iCloud", systemImage: "icloud", tint: .blue)
                    }

                    if asset.isEdited {
                        StatusBadge(title: "Modificato (escluso)", systemImage: "slider.horizontal.3", tint: .orange)
                    }

                    if asset.isSlowMo {
                        StatusBadge(title: "Slo-Mo (escluso)", systemImage: "slowmo", tint: .purple)
                    }
                }
            }
            .width(min: 170, ideal: 240)
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.isScanning && activeSummary.totalCount == 0 {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Scansione libreria Foto in corso…")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.hasActiveFilters {
            ContentUnavailableView {
                Label("Nessun risultato", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Nessun elemento in \"\(activeCategory.title)\" corrisponde ai filtri attivi.")
            } actions: {
                Button("Reimposta filtri") {
                    viewModel.resetFilters()
                }
            }
        } else {
            ContentUnavailableView(
                "Nessun elemento",
                systemImage: activeCategory.systemImage,
                description: Text("Non sono presenti elementi in \"\(activeCategory.title)\".")
            )
        }
    }

    private var subtitleText: String {
        let countText = "\(activeSummary.totalCount.formatted()) elementi"
        let formattedBytes = ByteCountFormatter.string(fromByteCount: activeSummary.totalBytes, countStyle: .file)
        let bytesText = activeSummary.hasEstimatedSizes ? "~\(formattedBytes)" : formattedBytes

        if activeSummary.excludedCount > 0 {
            return "\(countText) · \(bytesText) · \(activeSummary.excludedCount.formatted()) esclusi"
        }
        return "\(countText) · \(bytesText)"
    }

    private func formattedSize(for asset: ScannedAsset) -> String {
        let formatted = ByteCountFormatter.string(fromByteCount: asset.estimatedFileSize, countStyle: .file)
        return asset.isSizeEstimated ? "~\(formatted)" : formatted
    }

    private func detailsText(for asset: ScannedAsset) -> String {
        if let duration = asset.formattedDuration {
            return "\(asset.resolutionLabel) · \(duration)"
        }
        return asset.resolutionLabel
    }
}

private struct StatusBadge: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
    }
}
