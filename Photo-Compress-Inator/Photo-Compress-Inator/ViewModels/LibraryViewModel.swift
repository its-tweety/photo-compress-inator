import Foundation
import Observation

enum ScanPhase: Equatable, Sendable {
    case idle
    case scanning(processed: Int, total: Int)
    case completed
    case cancelled
}

@Observable
@MainActor
final class LibraryViewModel {
    // MARK: - Dipendenze
    private let scanner: any LibraryScanning
    private var scanTask: Task<Void, Never>?

    // MARK: - Stato permessi e scansione
    private(set) var authorizationState: LibraryAuthorizationState
    private(set) var scanPhase: ScanPhase = .idle

    // MARK: - Stato navigazione, filtri e ordinamento
    var selectedCategory: MediaCategory? = .photos {
        didSet { rebuildDisplayedAssets() }
    }
    var hideExcludedAssets: Bool = false {
        didSet { rebuildDisplayedAssets() }
    }
    var searchText: String = "" {
        didSet { rebuildDisplayedAssets() }
    }
    var sortOrder: [KeyPathComparator<ScannedAsset>] = [
        KeyPathComparator(\ScannedAsset.estimatedFileSize, order: .reverse)
    ] {
        didSet { rebuildDisplayedAssets() }
    }
    var selectedAssetIDs: Set<ScannedAsset.ID> = []

    // MARK: - Dati indicizzati per categoria
    private var assetsByCategory: [MediaCategory: [ScannedAsset]] = [
        .photos: [],
        .livePhotos: [],
        .videos: []
    ]
    private(set) var summaries: [MediaCategory: CategorySummary] = [
        .photos: .empty(for: .photos),
        .livePhotos: .empty(for: .livePhotos),
        .videos: .empty(for: .videos)
    ]
    private(set) var displayedAssets: [ScannedAsset] = []

    // MARK: - Computed properties per UI
    var totalAssetCount: Int {
        MediaCategory.allCases.reduce(0) { $0 + summary(for: $1).totalCount }
    }

    var totalEstimatedBytes: Int64 {
        MediaCategory.allCases.reduce(0) { $0 + summary(for: $1).totalBytes }
    }

    var hasEstimatedSizes: Bool {
        MediaCategory.allCases.contains { summary(for: $0).hasEstimatedSizes }
    }

    var isScanning: Bool {
        if case .scanning = scanPhase { return true }
        return false
    }

    var scanProgressFraction: Double? {
        guard case let .scanning(processed, total) = scanPhase, total > 0 else {
            return nil
        }
        return min(1.0, max(0.0, Double(processed) / Double(total)))
    }

    var hasActiveFilters: Bool {
        hideExcludedAssets || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Init & Azioni
    init(scanner: any LibraryScanning = LibraryScanner()) {
        self.scanner = scanner
        self.authorizationState = scanner.currentAuthorizationStatus()
    }

    func handleOnAppear() {
        if authorizationState.canScan, scanPhase == .idle {
            startScan()
        }
    }

    func refreshAuthorizationStatus() {
        let updated = scanner.currentAuthorizationStatus()
        authorizationState = updated
        if updated.canScan {
            if scanPhase == .idle {
                startScan()
            }
        } else {
            cancelScan()
        }
    }

    func requestAccessAndScan() async {
        let updated = await scanner.requestAuthorization()
        authorizationState = updated
        if updated.canScan {
            startScan()
        }
    }

    func startScan() {
        guard authorizationState.canScan else { return }

        scanTask?.cancel()
        scanTask = nil

        assetsByCategory = [
            .photos: [],
            .livePhotos: [],
            .videos: []
        ]
        summaries = [
            .photos: .empty(for: .photos),
            .livePhotos: .empty(for: .livePhotos),
            .videos: .empty(for: .videos)
        ]
        displayedAssets = []
        selectedAssetIDs = []
        scanPhase = .scanning(processed: 0, total: 0)

        scanTask = Task { [weak self] in
            guard let self else { return }
            for await update in scanner.scanLibrary(batchSize: 400) {
                if Task.isCancelled { break }
                self.scanPhase = .scanning(processed: update.processedCount, total: update.totalCount)
                self.appendBatch(update.batch)
                self.rebuildDisplayedAssets()
            }
            if !Task.isCancelled {
                self.scanPhase = .completed
                self.scanTask = nil
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        if case .scanning = scanPhase {
            scanPhase = .cancelled
        }
    }

    func resetFilters() {
        hideExcludedAssets = false
        searchText = ""
    }

    func summary(for category: MediaCategory) -> CategorySummary {
        summaries[category] ?? .empty(for: category)
    }

    // MARK: - Aggregazione e filtro locale

    private func appendBatch(_ batch: [ScannedAsset]) {
        guard !batch.isEmpty else { return }

        for asset in batch {
            assetsByCategory[asset.category, default: []].append(asset)

            var currentSummary = summaries[asset.category] ?? .empty(for: asset.category)
            currentSummary.totalCount += 1
            if asset.isExcludedInV1 {
                currentSummary.excludedCount += 1
            }
            currentSummary.totalBytes += asset.estimatedFileSize
            if asset.isSizeEstimated {
                currentSummary.hasEstimatedSizes = true
            }
            summaries[asset.category] = currentSummary
        }
    }

    private func rebuildDisplayedAssets() {
        guard let category = selectedCategory else {
            displayedAssets = []
            return
        }

        let base = assetsByCategory[category] ?? []
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = base.filter { asset in
            if hideExcludedAssets && asset.isExcludedInV1 {
                return false
            }
            if !trimmedQuery.isEmpty && !asset.filename.localizedStandardContains(trimmedQuery) {
                return false
            }
            return true
        }

        displayedAssets = filtered.sorted(using: sortOrder)
    }
}
