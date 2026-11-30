import Foundation
import Observation

enum ScanPhase: Equatable, Sendable {
    case idle
    case scanning(processed: Int, total: Int)
    case completed
    case cancelled
}

enum SidebarDestination: Hashable, Sendable {
    case category(MediaCategory)
    case autoSelection
}

struct AutoSelectionEvaluation: Sendable {
    let candidates: [ScannedAsset]
    let countByCategory: [MediaCategory: Int]
    let bytesByCategory: [MediaCategory: Int64]
    let totalBytes: Int64
    let skippedExcludedCount: Int
}

@Observable
@MainActor
final class LibraryViewModel {
    // MARK: - Dipendenze
    private let scanner: any LibraryScanning
    private let thumbnailService: (any ThumbnailProviding)?
    private var scanTask: Task<Void, Never>?

    // MARK: - Stato permessi e scansione
    private(set) var authorizationState: LibraryAuthorizationState
    private(set) var scanPhase: ScanPhase = .idle

    // MARK: - Stato navigazione, filtri e ordinamento
    var sidebarSelection: SidebarDestination? = .category(.photos) {
        didSet {
            if case let .category(category) = sidebarSelection, selectedCategory != category {
                selectedCategory = category
            }
        }
    }

    var selectedCategory: MediaCategory? = .photos {
        didSet {
            if let category = selectedCategory, sidebarSelection != .category(category) {
                sidebarSelection = .category(category)
            }
            rebuildDisplayedAssets()
        }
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

    /// Evidenziazione riga nella `Table` (pilota `InspectorView`).
    var selectedAssetIDs: Set<ScannedAsset.ID> = []

    /// Spunta persistente per compressione manuale (conservata tra categorie).
    private(set) var checkedAssetIDs: Set<ScannedAsset.ID> = []

    // MARK: - Revisione pre-esecuzione (ponte verso Milestone 3)
    var activeReviewSession: ReviewSession?
    var lastConfirmedReviewNotice: String?

    // MARK: - Dati indicizzati per categoria e ID
    private var assetsByCategory: [MediaCategory: [ScannedAsset]] = [
        .photos: [],
        .livePhotos: [],
        .videos: []
    ]
    private var assetsByID: [ScannedAsset.ID: ScannedAsset] = [:]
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

    var inspectedAsset: ScannedAsset? {
        guard selectedAssetIDs.count == 1, let id = selectedAssetIDs.first else {
            return nil
        }
        return assetsByID[id]
    }

    var highlightedAssets: [ScannedAsset] {
        selectedAssetIDs.compactMap { assetsByID[$0] }
    }

    var checkedAssets: [ScannedAsset] {
        checkedAssetIDs
            .compactMap { assetsByID[$0] }
            .filter { !$0.isExcludedInV1 }
            .sorted { $0.estimatedFileSize > $1.estimatedFileSize }
    }

    var checkedTotalBytes: Int64 {
        checkedAssets.reduce(0) { $0 + $1.estimatedFileSize }
    }

    // MARK: - Init & Azioni
    init(
        scanner: any LibraryScanning = LibraryScanner(),
        thumbnailService: (any ThumbnailProviding)? = nil
    ) {
        self.scanner = scanner
        self.thumbnailService = thumbnailService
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
        assetsByID.removeAll()
        summaries = [
            .photos: .empty(for: .photos),
            .livePhotos: .empty(for: .livePhotos),
            .videos: .empty(for: .videos)
        ]
        displayedAssets = []
        selectedAssetIDs = []
        checkedAssetIDs.removeAll()
        scanPhase = .scanning(processed: 0, total: 0)

        if let thumbnailService {
            Task {
                await thumbnailService.resetCache()
            }
        }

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

    // MARK: - Spunte persistenti per compressione manuale

    func isChecked(_ id: ScannedAsset.ID) -> Bool {
        checkedAssetIDs.contains(id)
    }

    func toggleChecked(for asset: ScannedAsset) {
        guard !asset.isExcludedInV1 else { return }
        if checkedAssetIDs.contains(asset.id) {
            checkedAssetIDs.remove(asset.id)
        } else {
            checkedAssetIDs.insert(asset.id)
        }
    }

    func setChecked(_ checked: Bool, for asset: ScannedAsset) {
        guard !asset.isExcludedInV1 else { return }
        if checked {
            checkedAssetIDs.insert(asset.id)
        } else {
            checkedAssetIDs.remove(asset.id)
        }
    }

    func checkEligible(assets: [ScannedAsset]) {
        for asset in assets where !asset.isExcludedInV1 {
            checkedAssetIDs.insert(asset.id)
        }
    }

    func uncheck(assets: [ScannedAsset]) {
        for asset in assets {
            checkedAssetIDs.remove(asset.id)
        }
    }

    func checkAllVisibleEligible() {
        checkEligible(assets: displayedAssets)
    }

    func uncheckAllInCurrentCategory() {
        guard let category = selectedCategory else { return }
        let categoryAssets = assetsByCategory[category] ?? []
        uncheck(assets: categoryAssets)
    }

    func clearAllChecked() {
        checkedAssetIDs.removeAll()
    }

    func checkedCount(for category: MediaCategory) -> Int {
        let categoryAssets = assetsByCategory[category] ?? []
        return categoryAssets.reduce(0) { count, asset in
            count + (checkedAssetIDs.contains(asset.id) ? 1 : 0)
        }
    }

    // MARK: - Valutazione Regole Automatiche

    func evaluateAutoSelection(rule: AutoSelectionRule) -> AutoSelectionEvaluation {
        var candidates: [ScannedAsset] = []
        var countByCategory: [MediaCategory: Int] = [
            .photos: 0,
            .livePhotos: 0,
            .videos: 0
        ]
        var bytesByCategory: [MediaCategory: Int64] = [
            .photos: 0,
            .livePhotos: 0,
            .videos: 0
        ]
        var totalBytes: Int64 = 0
        var skippedExcludedCount = 0

        for category in MediaCategory.allCases {
            guard rule.isEnabled(for: category) else { continue }
            let threshold = rule.minBytes(for: category)
            let assets = assetsByCategory[category] ?? []

            for asset in assets where asset.estimatedFileSize >= threshold {
                if asset.isExcludedInV1 {
                    skippedExcludedCount += 1
                    continue
                }
                candidates.append(asset)
                countByCategory[category, default: 0] += 1
                bytesByCategory[category, default: 0] += asset.estimatedFileSize
                totalBytes += asset.estimatedFileSize
            }
        }

        candidates.sort { $0.estimatedFileSize > $1.estimatedFileSize }

        return AutoSelectionEvaluation(
            candidates: candidates,
            countByCategory: countByCategory,
            bytesByCategory: bytesByCategory,
            totalBytes: totalBytes,
            skippedExcludedCount: skippedExcludedCount
        )
    }

    // MARK: - Sessione di Revisione e Conferma

    func openManualReview() {
        let candidates = checkedAssets
        guard !candidates.isEmpty else { return }
        activeReviewSession = ReviewSession(source: .manual, candidates: candidates)
    }

    func openAutoReview(rule: AutoSelectionRule) {
        let evaluation = evaluateAutoSelection(rule: rule)
        guard !evaluation.candidates.isEmpty else { return }
        activeReviewSession = ReviewSession(source: .automatic(rule), candidates: evaluation.candidates)
    }

    func handleReviewConfirmed(assets: [ScannedAsset], profile: CompressionProfile) {
        activeReviewSession = nil
        let totalBytes = assets.reduce(Int64(0)) { $0 + $1.estimatedFileSize }
        let formattedBytes = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        lastConfirmedReviewNotice = "\(assets.count.formatted()) elementi (\(formattedBytes)) confermati con profilo \"\(profile.preset.title)\". Pronto per la compressione — il motore sarà attivo dalla Milestone 3."
    }

    // MARK: - Aggregazione e filtro locale

    private func appendBatch(_ batch: [ScannedAsset]) {
        guard !batch.isEmpty else { return }

        for asset in batch {
            assetsByCategory[asset.category, default: []].append(asset)
            assetsByID[asset.id] = asset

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
