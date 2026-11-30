import Foundation
import Photos

struct ScanBatchUpdate: Sendable {
    let batch: [ScannedAsset]
    let processedCount: Int
    let totalCount: Int
}

protocol LibraryScanning: Sendable {
    func currentAuthorizationStatus() -> LibraryAuthorizationState
    func requestAuthorization() async -> LibraryAuthorizationState
    func scanLibrary(batchSize: Int) -> AsyncStream<ScanBatchUpdate>
}

actor LibraryScanner: LibraryScanning {
    nonisolated func currentAuthorizationStatus() -> LibraryAuthorizationState {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return LibraryAuthorizationState(phStatus: status)
    }

    func requestAuthorization() async -> LibraryAuthorizationState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return LibraryAuthorizationState(phStatus: status)
    }

    nonisolated func scanLibrary(batchSize: Int = 400) -> AsyncStream<ScanBatchUpdate> {
        let safeBatchSize = max(1, batchSize)
        return AsyncStream { continuation in
            let workerTask = Task.detached(priority: .userInitiated) {
                await self.performScan(batchSize: safeBatchSize, continuation: continuation)
            }
            continuation.onTermination = { _ in
                workerTask.cancel()
            }
        }
    }

    // MARK: - Scansione interna (eseguita sull'executor dell'actor, mai su @MainActor)

    private func performScan(
        batchSize: Int,
        continuation: AsyncStream<ScanBatchUpdate>.Continuation
    ) async {
        defer { continuation.finish() }

        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )

        let fetchResult = PHAsset.fetchAssets(with: options)
        let totalCount = fetchResult.count
        guard totalCount > 0 else { return }

        var index = 0
        while index < totalCount {
            if Task.isCancelled { break }

            let batchEnd = min(index + batchSize, totalCount)
            let batch: [ScannedAsset] = autoreleasepool {
                var items: [ScannedAsset] = []
                items.reserveCapacity(batchEnd - index)
                for currentIndex in index..<batchEnd {
                    if Task.isCancelled { break }
                    let asset = fetchResult.object(at: currentIndex)
                    if let scanned = Self.makeScannedAsset(from: asset) {
                        items.append(scanned)
                    }
                }
                return items
            }

            if Task.isCancelled { break }

            if !batch.isEmpty || batchEnd == totalCount {
                continuation.yield(
                    ScanBatchUpdate(
                        batch: batch,
                        processedCount: batchEnd,
                        totalCount: totalCount
                    )
                )
            }

            index = batchEnd
            await Task.yield()
        }
    }

    // MARK: - Mapping e classificazione PhotoKit (solo metadati locali)

    private static func makeScannedAsset(from asset: PHAsset) -> ScannedAsset? {
        guard let category = classify(asset) else { return nil }

        let resources = PHAssetResource.assetResources(for: asset)
        let exclusions = detectExclusions(asset: asset, resources: resources)
        let primary = primaryResources(for: category, from: resources)
        let sizeInfo = resolveFileSize(for: asset, category: category, primaryResources: primary)
        let isLocal = !primary.isEmpty && primary.allSatisfy { isResourceLocallyAvailable($0) }

        let filename =
            primary.first(where: { $0.type == .photo || $0.type == .video })?.originalFilename
            ?? primary.first?.originalFilename
            ?? "Asset-\(asset.localIdentifier.prefix(8))"

        return ScannedAsset(
            id: asset.localIdentifier,
            filename: filename,
            category: category,
            creationDate: asset.creationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.duration,
            estimatedFileSize: sizeInfo.bytes,
            isSizeEstimated: sizeInfo.isEstimated,
            isLocallyAvailable: isLocal,
            isEdited: exclusions.isEdited,
            isSlowMo: exclusions.isSlowMo,
            isFavorite: asset.isFavorite
        )
    }

    private static func classify(_ asset: PHAsset) -> MediaCategory? {
        switch asset.mediaType {
        case .video:
            return .videos
        case .image:
            return asset.mediaSubtypes.contains(.photoLive) ? .livePhotos : .photos
        case .unknown, .audio:
            return nil
        @unknown default:
            return nil
        }
    }

    private static func detectExclusions(
        asset: PHAsset,
        resources: [PHAssetResource]
    ) -> (isEdited: Bool, isSlowMo: Bool) {
        let isSlowMo = asset.mediaType == .video && asset.mediaSubtypes.contains(.videoHighFrameRate)
        let isEdited = resources.contains {
            $0.type == .adjustmentData || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo
        }
        return (isEdited: isEdited, isSlowMo: isSlowMo)
    }

    private static func primaryResources(
        for category: MediaCategory,
        from resources: [PHAssetResource]
    ) -> [PHAssetResource] {
        switch category {
        case .photos:
            resources.filter { $0.type == .photo }
        case .livePhotos:
            resources.filter { $0.type == .photo || $0.type == .pairedVideo }
        case .videos:
            resources.filter { $0.type == .video }
        }
    }

    private static func resolveFileSize(
        for asset: PHAsset,
        category: MediaCategory,
        primaryResources: [PHAssetResource]
    ) -> (bytes: Int64, isEstimated: Bool) {
        let kvcBytes: Int64 = primaryResources.reduce(0) { partialResult, resource in
            let value = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
            return partialResult + max(0, value)
        }

        if kvcBytes > 0 {
            return (bytes: kvcBytes, isEstimated: false)
        }

        let pixelCount = Int64(max(0, asset.pixelWidth)) * Int64(max(0, asset.pixelHeight))
        switch category {
        case .photos:
            let estimated = max(pixelCount / 4, 100_000)
            return (bytes: estimated, isEstimated: true)
        case .livePhotos:
            let estimated = max(pixelCount / 4, 100_000) + 2_500_000
            return (bytes: estimated, isEstimated: true)
        case .videos:
            let bytesPerSecond: Int64 = if pixelCount >= 3840 * 2160 {
                5_500_000
            } else if pixelCount >= 1920 * 1080 {
                2_000_000
            } else {
                1_000_000
            }
            let estimated = max(Int64(Double(bytesPerSecond) * max(asset.duration, 1.0)), 500_000)
            return (bytes: estimated, isEstimated: true)
        }
    }

    private static func isResourceLocallyAvailable(_ resource: PHAssetResource) -> Bool {
        (resource.value(forKey: "locallyAvailable") as? NSNumber)?.boolValue ?? false
    }
}
