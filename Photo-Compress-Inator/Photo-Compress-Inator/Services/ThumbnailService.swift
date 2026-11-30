import AppKit
import CoreGraphics
import Foundation
import os
import Photos

enum ThumbnailQuality: Hashable, Sendable {
    /// Miniature compatte per righe di tabella e lista revisione (80×80 px, .fastFormat).
    case tableRow
    /// Anteprima più nitida per il pannello Inspector (600×600 px, .highQualityFormat).
    case inspectorPreview

    var pixelSize: CGSize {
        switch self {
        case .tableRow: CGSize(width: 80, height: 80)
        case .inspectorPreview: CGSize(width: 600, height: 600)
        }
    }

    var contentMode: PHImageContentMode {
        switch self {
        case .tableRow: .aspectFill
        case .inspectorPreview: .aspectFit
        }
    }
}

protocol ThumbnailProviding: Sendable {
    func thumbnail(for assetID: String, quality: ThumbnailQuality) async -> CGImage?
    func preheat(assetIDs: [String], quality: ThumbnailQuality) async
    func stopPreheating(assetIDs: [String], quality: ThumbnailQuality) async
    func resetCache() async
}

actor ThumbnailService: ThumbnailProviding {
    private struct CacheKey: Hashable {
        let assetID: String
        let quality: ThumbnailQuality
    }

    private struct PendingRequestState: Sendable {
        var continuation: CheckedContinuation<CGImage?, Never>?
        var requestID: PHImageRequestID?
        var isFinished = false
    }

    private final class LRUCache {
        private let capacity: Int
        private var storage: [CacheKey: CGImage] = [:]
        private var accessOrder: [CacheKey] = []

        init(capacity: Int) {
            self.capacity = capacity
        }

        func value(for key: CacheKey) -> CGImage? {
            guard let image = storage[key] else { return nil }
            touch(key)
            return image
        }

        func insert(_ image: CGImage, for key: CacheKey) {
            storage[key] = image
            touch(key)
            while accessOrder.count > capacity {
                let oldest = accessOrder.removeFirst()
                storage.removeValue(forKey: oldest)
            }
        }

        func removeAll() {
            storage.removeAll()
            accessOrder.removeAll()
        }

        private func touch(_ key: CacheKey) {
            if let existingIndex = accessOrder.firstIndex(of: key) {
                accessOrder.remove(at: existingIndex)
            }
            accessOrder.append(key)
        }
    }

    private let imageManager = PHCachingImageManager()
    private let tableRowCache = LRUCache(capacity: 350)
    private let inspectorCache = LRUCache(capacity: 24)
    private let maxPreheatBatchSize = 40

    func thumbnail(for assetID: String, quality: ThumbnailQuality) async -> CGImage? {
        if Task.isCancelled { return nil }

        let key = CacheKey(assetID: assetID, quality: quality)
        if let cached = cache(for: quality).value(for: key) {
            return cached
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil)
        guard let asset = fetchResult.firstObject else {
            return nil
        }

        let cgImage = await requestImage(for: asset, quality: quality)
        if let cgImage, !Task.isCancelled {
            cache(for: quality).insert(cgImage, for: key)
        }
        return cgImage
    }

    func preheat(assetIDs: [String], quality: ThumbnailQuality) async {
        guard !assetIDs.isEmpty else { return }
        let limitedIDs = Array(assetIDs.prefix(maxPreheatBatchSize))
        let assets = fetchAssets(withIDs: limitedIDs)
        guard !assets.isEmpty else { return }

        let options = makeImageRequestOptions(for: quality)
        imageManager.startCachingImages(
            for: assets,
            targetSize: quality.pixelSize,
            contentMode: quality.contentMode,
            options: options
        )
    }

    func stopPreheating(assetIDs: [String], quality: ThumbnailQuality) async {
        guard !assetIDs.isEmpty else { return }
        let limitedIDs = Array(assetIDs.prefix(maxPreheatBatchSize))
        let assets = fetchAssets(withIDs: limitedIDs)
        guard !assets.isEmpty else { return }

        let options = makeImageRequestOptions(for: quality)
        imageManager.stopCachingImages(
            for: assets,
            targetSize: quality.pixelSize,
            contentMode: quality.contentMode,
            options: options
        )
    }

    func resetCache() async {
        tableRowCache.removeAll()
        inspectorCache.removeAll()
        imageManager.stopCachingImagesForAllAssets()
    }

    // MARK: - Helpers privati

    private func cache(for quality: ThumbnailQuality) -> LRUCache {
        switch quality {
        case .tableRow: tableRowCache
        case .inspectorPreview: inspectorCache
        }
    }

    private func fetchAssets(withIDs ids: [String]) -> [PHAsset] {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        return assets
    }

    private func makeImageRequestOptions(for quality: ThumbnailQuality) -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        // Vincolo critico Milestone 2: zero download da iCloud.
        options.isNetworkAccessAllowed = false
        options.isSynchronous = false
        options.resizeMode = .fast
        switch quality {
        case .tableRow:
            options.deliveryMode = .fastFormat
        case .inspectorPreview:
            options.deliveryMode = .highQualityFormat
        }
        return options
    }

    private func cancelPhotoKitRequest(_ requestID: PHImageRequestID) {
        imageManager.cancelImageRequest(requestID)
    }

    private func requestImage(for asset: PHAsset, quality: ThumbnailQuality) async -> CGImage? {
        let options = makeImageRequestOptions(for: quality)
        let stateLock = OSAllocatedUnfairLock(initialState: PendingRequestState())

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                let shouldCancelImmediately = stateLock.withLock { state -> Bool in
                    if state.isFinished || Task.isCancelled {
                        state.isFinished = true
                        return true
                    }
                    state.continuation = continuation
                    return false
                }

                if shouldCancelImmediately {
                    continuation.resume(returning: nil)
                    return
                }

                let requestID = imageManager.requestImage(
                    for: asset,
                    targetSize: quality.pixelSize,
                    contentMode: quality.contentMode,
                    options: options
                ) { nsImage, info in
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false

                    if quality == .inspectorPreview && isDegraded && !isCancelled {
                        return
                    }

                    let cgImage: CGImage? = isCancelled
                        ? nil
                        : nsImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)

                    let pendingContinuation = stateLock.withLock { state -> CheckedContinuation<CGImage?, Never>? in
                        guard !state.isFinished else { return nil }
                        state.isFinished = true
                        let cont = state.continuation
                        state.continuation = nil
                        return cont
                    }
                    pendingContinuation?.resume(returning: cgImage)
                }

                if requestID == PHInvalidImageRequestID {
                    let pendingContinuation = stateLock.withLock { state -> CheckedContinuation<CGImage?, Never>? in
                        guard !state.isFinished else { return nil }
                        state.isFinished = true
                        let cont = state.continuation
                        state.continuation = nil
                        return cont
                    }
                    pendingContinuation?.resume(returning: nil)
                } else {
                    let shouldCancelRequest = stateLock.withLock { state -> Bool in
                        if state.isFinished {
                            return true
                        }
                        state.requestID = requestID
                        return false
                    }
                    if shouldCancelRequest {
                        imageManager.cancelImageRequest(requestID)
                    }
                }
            }
        } onCancel: {
            let (pendingContinuation, requestIDToCancel) = stateLock.withLock { state -> (CheckedContinuation<CGImage?, Never>?, PHImageRequestID?) in
                guard !state.isFinished else { return (nil, nil) }
                state.isFinished = true
                let cont = state.continuation
                state.continuation = nil
                let reqID = state.requestID
                state.requestID = nil
                return (cont, reqID)
            }
            pendingContinuation?.resume(returning: nil)
            if let requestIDToCancel {
                Task {
                    await self.cancelPhotoKitRequest(requestIDToCancel)
                }
            }
        }
    }
}
