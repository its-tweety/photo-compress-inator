import Foundation
import os
import Photos

struct DownloadedPhotoResource: Sendable {
    let fileURL: URL
    let originalFilename: String
    let fileSizeBytes: Int64
}

enum CloudDownloadError: LocalizedError, Sendable {
    case assetNotFound(assetID: String)
    case primaryResourceNotFound(assetID: String)
    case modifiedAssetExcludedInV1(assetID: String)
    case temporaryDirectoryUnavailable
    case downloadFailed(underlyingDescription: String)

    var errorDescription: String? {
        switch self {
        case let .assetNotFound(assetID):
            "Asset non trovato in libreria (\(assetID))."
        case let .primaryResourceNotFound(assetID):
            "Risorsa foto principale non trovata (\(assetID))."
        case let .modifiedAssetExcludedInV1(assetID):
            "Asset modificato rilevato prima del download ed escluso in v1 (\(assetID))."
        case .temporaryDirectoryUnavailable:
            "Impossibile creare la cartella temporanea di lavoro."
        case let .downloadFailed(underlyingDescription):
            "Download iCloud non riuscito: \(underlyingDescription)"
        }
    }
}

protocol CloudDownloading: Sendable {
    func cleanupAllTemporaryFiles() async
    func makeJobTemporaryDirectory(jobID: UUID) async throws -> URL
    func removeTemporaryDirectory(_ url: URL) async
    func downloadPrimaryPhoto(
        forAssetID assetID: String,
        into directoryURL: URL,
        maxRetries: Int,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedPhotoResource
}

actor CloudDownloadManager: CloudDownloading {
    static let rootTempFolderName = "PhotoCompressInatorTemp"

    private struct PendingDownloadState: Sendable {
        var continuation: CheckedContinuation<Void, any Error>?
        var isFinished = false
    }

    private var rootTempDirectoryURL: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.rootTempFolderName, isDirectory: true)
    }

    func cleanupAllTemporaryFiles() async {
        let rootURL = rootTempDirectoryURL
        guard FileManager.default.fileExists(atPath: rootURL.path) else { return }
        try? FileManager.default.removeItem(at: rootURL)
    }

    func makeJobTemporaryDirectory(jobID: UUID) async throws -> URL {
        let jobDir = rootTempDirectoryURL.appendingPathComponent(jobID.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: jobDir, withIntermediateDirectories: true)
            return jobDir
        } catch {
            throw CloudDownloadError.temporaryDirectoryUnavailable
        }
    }

    func removeTemporaryDirectory(_ url: URL) async {
        try? FileManager.default.removeItem(at: url)
    }

    func downloadPrimaryPhoto(
        forAssetID assetID: String,
        into directoryURL: URL,
        maxRetries: Int = 2,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws -> DownloadedPhotoResource {
        try Task.checkCancellation()

        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            throw CloudDownloadError.assetNotFound(assetID: assetID)
        }

        let resources = PHAssetResource.assetResources(for: asset)
        let hasEdits = resources.contains { resource in
            resource.type == .adjustmentData || resource.type == .fullSizePhoto || resource.type == .fullSizeVideo
        }
        if hasEdits {
            throw CloudDownloadError.modifiedAssetExcludedInV1(assetID: assetID)
        }

        guard let primaryPhotoResource = resources.first(where: { $0.type == .photo }) else {
            throw CloudDownloadError.primaryResourceNotFound(assetID: assetID)
        }

        let originalFilename = primaryPhotoResource.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFilename = Self.sanitizedFilename(originalFilename.isEmpty ? "photo.jpg" : originalFilename)

        let sourceDir = directoryURL.appendingPathComponent("source", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        } catch {
            throw CloudDownloadError.temporaryDirectoryUnavailable
        }

        let destinationURL = sourceDir.appendingPathComponent(safeFilename, isDirectory: false)
        let retryLimit = max(0, maxRetries)

        for attempt in 0...retryLimit {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: destinationURL)

            do {
                try await performWriteData(
                    for: primaryPhotoResource,
                    to: destinationURL,
                    progressHandler: progressHandler
                )
                let values = try? destinationURL.resourceValues(forKeys: [.fileSizeKey])
                let fileSizeBytes = Int64(values?.fileSize ?? 0)
                return DownloadedPhotoResource(
                    fileURL: destinationURL,
                    originalFilename: safeFilename,
                    fileSizeBytes: fileSizeBytes
                )
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: destinationURL)
                throw CancellationError()
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)

                if Task.isCancelled {
                    throw CancellationError()
                }
                if Self.isDiskSpaceError(error) || attempt >= retryLimit {
                    throw CloudDownloadError.downloadFailed(underlyingDescription: error.localizedDescription)
                }

                let backoffSeconds = attempt == 0 ? 1.5 : 3.0
                try await Task.sleep(for: .seconds(backoffSeconds))
            }
        }

        throw CloudDownloadError.downloadFailed(underlyingDescription: "Tentativi di download esauriti.")
    }

    // MARK: - Helpers privati

    private func performWriteData(
        for resource: PHAssetResource,
        to destinationURL: URL,
        progressHandler: @escaping @Sendable (Double) -> Void
    ) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { progress in
            progressHandler(min(1.0, max(0.0, progress)))
        }

        let stateLock = OSAllocatedUnfairLock(initialState: PendingDownloadState())

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let shouldCancelImmediately = stateLock.withLock { state -> Bool in
                    if state.isFinished || Task.isCancelled {
                        state.isFinished = true
                        return true
                    }
                    state.continuation = continuation
                    return false
                }

                if shouldCancelImmediately {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                PHAssetResourceManager.default().writeData(
                    for: resource,
                    toFile: destinationURL,
                    options: options
                ) { error in
                    let pendingContinuation = stateLock.withLock { state -> CheckedContinuation<Void, any Error>? in
                        guard !state.isFinished else { return nil }
                        state.isFinished = true
                        let cont = state.continuation
                        state.continuation = nil
                        return cont
                    }

                    guard let pendingContinuation else { return }
                    if let error {
                        if Self.isPhotoKitCancelledError(error) {
                            pendingContinuation.resume(throwing: CancellationError())
                        } else {
                            pendingContinuation.resume(throwing: error)
                        }
                    } else {
                        pendingContinuation.resume(returning: ())
                    }
                }
            }
        } onCancel: {
            let pendingContinuation = stateLock.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard !state.isFinished else { return nil }
                state.isFinished = true
                let cont = state.continuation
                state.continuation = nil
                return cont
            }
            pendingContinuation?.resume(throwing: CancellationError())
        }
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let lastComponent = (raw as NSString).lastPathComponent
        return lastComponent.isEmpty ? "photo.jpg" : lastComponent
    }

    private static func isDiskSpaceError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileWriteOutOfSpace.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
            return true
        }
        return false
    }

    private static func isPhotoKitCancelledError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.userCancelled.rawValue {
            return true
        }
        if nsError.domain == PHPhotosErrorDomain && nsError.code == PHPhotosError.userCancelled.rawValue {
            return true
        }
        return false
    }
}
