import Foundation
import Observation
import os

@Observable
@MainActor
final class CompressionQueueViewModel {
    // MARK: - Dipendenze
    private let downloadManager: any CloudDownloading
    private let imageCompressor: any ImageCompressing
    private let committer: any LibraryCommitting
    private var queueTask: Task<Void, Never>?

    // MARK: - Stato osservabile
    private(set) var jobs: [CompressionJob] = []
    private(set) var phase: QueuePhase = .idle
    private(set) var logs: [QueueLogEntry] = []
    private(set) var pendingDeletionIDs: [String] = []
    private(set) var deletionState: BatchDeletionState = .idle
    private(set) var activeProfile: CompressionProfile?

    // MARK: - Metriche calcolate
    var isRunning: Bool { phase == .running }
    var totalCount: Int { jobs.count }

    var completedCount: Int {
        jobs.filter(\.status.isTerminal).count
    }

    var succeededCount: Int {
        jobs.reduce(0) { count, job in
            if case .succeeded = job.status { return count + 1 }
            return count
        }
    }

    var skippedCount: Int {
        jobs.reduce(0) { count, job in
            switch job.status {
            case .skippedAlreadyOptimized, .skippedUnsupported:
                return count + 1
            default:
                return count
            }
        }
    }

    var failedCount: Int {
        jobs.reduce(0) { count, job in
            if case .failed = job.status { return count + 1 }
            return count
        }
    }

    var totalOriginalBytesSucceeded: Int64 {
        jobs.reduce(0) { sum, job in
            if case let .succeeded(_, originalBytes, _, _, _) = job.status {
                return sum + originalBytes
            }
            return sum
        }
    }

    var totalCompressedBytesSucceeded: Int64 {
        jobs.reduce(0) { sum, job in
            if case let .succeeded(_, _, compressedBytes, _, _) = job.status {
                return sum + compressedBytes
            }
            return sum
        }
    }

    var totalSavedBytes: Int64 {
        max(0, totalOriginalBytesSucceeded - totalCompressedBytesSucceeded)
    }

    var averageSavingsPercent: Double {
        guard totalOriginalBytesSucceeded > 0 else { return 0 }
        return (Double(totalSavedBytes) / Double(totalOriginalBytesSucceeded)) * 100.0
    }

    var overallProgress: Double {
        guard !jobs.isEmpty else { return 0 }
        let totalWeight = jobs.reduce(0.0) { partial, job in
            switch job.status {
            case .queued:
                return partial
            case let .downloading(progress):
                return partial + (0.35 * min(1.0, max(0.0, progress)))
            case .compressing:
                return partial + 0.55
            case .committing:
                return partial + 0.80
            case .succeeded, .skippedAlreadyOptimized, .skippedUnsupported, .failed, .cancelled:
                return partial + 1.0
            }
        }
        return min(1.0, max(0.0, totalWeight / Double(jobs.count)))
    }

    var canDeletePendingOriginals: Bool {
        !isRunning && !pendingDeletionIDs.isEmpty && deletionState != .deleting
    }

    // MARK: - Init & Azioni

    init(
        downloadManager: any CloudDownloading = CloudDownloadManager(),
        imageCompressor: any ImageCompressing = ImageCompressor(),
        committer: any LibraryCommitting = LibraryCommitter()
    ) {
        self.downloadManager = downloadManager
        self.imageCompressor = imageCompressor
        self.committer = committer
    }

    func cleanupTempOnLaunch() async {
        await downloadManager.cleanupAllTemporaryFiles()
    }

    func startQueue(assets: [ScannedAsset], profile: CompressionProfile, photoConcurrency: Int) {
        guard !isRunning, !assets.isEmpty else { return }

        let maxConcurrentPhotos = min(4, max(1, photoConcurrency))
        jobs = assets.map { CompressionJob(asset: $0, profile: profile) }
        logs = []
        pendingDeletionIDs = []
        deletionState = .idle
        activeProfile = profile
        phase = .running

        appendLog(
            .info,
            "Avvio coda: \(assets.count.formatted()) elementi (concorrenza foto: \(maxConcurrentPhotos), profilo: \(profile.preset.title))."
        )

        queueTask = Task { [weak self] in
            guard let self else { return }
            await self.runQueue(maxConcurrentPhotos: maxConcurrentPhotos)
        }
    }

    func cancelQueue() {
        guard isRunning else { return }
        queueTask?.cancel()
        for index in jobs.indices where jobs[index].status == .queued {
            jobs[index].status = .cancelled
            jobs[index].finishedAt = Date()
        }
    }

    func executeBatchDeleteOriginals() async -> Bool {
        guard canDeletePendingOriginals else { return false }

        deletionState = .deleting
        let idsToDelete = pendingDeletionIDs

        do {
            let deletedCount = try await committer.batchDeleteOriginals(assetIDs: idsToDelete)
            pendingDeletionIDs.removeAll()
            deletionState = .deleted(count: deletedCount)
            appendLog(.success, "Spostati \(deletedCount.formatted()) originali in Eliminati di recente.")
            return true
        } catch LibraryCommitError.userCancelledDeletion {
            deletionState = .userCancelled
            appendLog(.info, "Eliminazione degli originali annullata dall'utente.")
            return false
        } catch {
            deletionState = .failed(message: error.localizedDescription)
            appendLog(.error, "Errore durante l'eliminazione batch: \(error.localizedDescription)")
            return false
        }
    }

    func clearFinishedQueue() {
        guard !isRunning else { return }
        jobs = []
        logs = []
        pendingDeletionIDs = []
        deletionState = .idle
        activeProfile = nil
        phase = .idle
    }

    // MARK: - Orchestrazione privata

    private func runQueue(maxConcurrentPhotos: Int) async {
        let snapshots = jobs.map { ($0.id, $0.asset, $0.profile) }
        let downloadManager = self.downloadManager
        let imageCompressor = self.imageCompressor
        let committer = self.committer

        let updateStatus: @MainActor @Sendable (UUID, CompressionJobStatus) -> Void = { [weak self] jobID, status in
            self?.updateJobStatus(jobID: jobID, status: status)
        }
        let appendLog: @MainActor @Sendable (QueueLogLevel, String) -> Void = { [weak self] level, message in
            self?.appendLog(level, message)
        }
        let recordPendingDeletion: @MainActor @Sendable (String) -> Void = { [weak self] assetID in
            self?.recordPendingDeletion(assetID: assetID)
        }

        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            var activeCount = 0

            while nextIndex < snapshots.count || activeCount > 0 {
                while activeCount < maxConcurrentPhotos, nextIndex < snapshots.count, !Task.isCancelled {
                    let item = snapshots[nextIndex]
                    nextIndex += 1
                    activeCount += 1

                    group.addTask {
                        await Self.executeSingleJob(
                            jobID: item.0,
                            asset: item.1,
                            profile: item.2,
                            downloadManager: downloadManager,
                            imageCompressor: imageCompressor,
                            committer: committer,
                            updateStatus: updateStatus,
                            appendLog: appendLog,
                            recordPendingDeletion: recordPendingDeletion
                        )
                    }
                }

                if activeCount > 0 {
                    await group.next()
                    activeCount -= 1
                } else {
                    break
                }
            }
        }

        if Task.isCancelled {
            for index in jobs.indices where !jobs[index].status.isTerminal {
                jobs[index].status = .cancelled
                jobs[index].finishedAt = Date()
            }
            phase = .cancelled
            appendLog(.warning, "Coda annullata dall'utente.")
        } else {
            phase = .completed
            appendLog(
                .info,
                "Coda completata: \(succeededCount) riusciti, \(skippedCount) saltati, \(failedCount) errori."
            )
        }

        queueTask = nil
    }

    private func updateJobStatus(jobID: UUID, status: CompressionJobStatus) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if jobs[index].startedAt == nil && status != .queued {
            jobs[index].startedAt = Date()
        }
        jobs[index].status = status
        if status.isTerminal {
            jobs[index].finishedAt = Date()
        }
    }

    private func recordPendingDeletion(assetID: String) {
        if !pendingDeletionIDs.contains(assetID) {
            pendingDeletionIDs.append(assetID)
        }
    }

    private func appendLog(_ level: QueueLogLevel, _ message: String) {
        logs.append(QueueLogEntry(level: level, message: message))
    }

    private nonisolated static func executeSingleJob(
        jobID: UUID,
        asset: ScannedAsset,
        profile: CompressionProfile,
        downloadManager: any CloudDownloading,
        imageCompressor: any ImageCompressing,
        committer: any LibraryCommitting,
        updateStatus: @escaping @MainActor @Sendable (UUID, CompressionJobStatus) -> Void,
        appendLog: @escaping @MainActor @Sendable (QueueLogLevel, String) -> Void,
        recordPendingDeletion: @escaping @MainActor @Sendable (String) -> Void
    ) async {
        if Task.isCancelled {
            await updateStatus(jobID, .cancelled)
            return
        }

        if asset.isExcludedInV1 {
            await updateStatus(jobID, .skippedUnsupported(reason: "Asset escluso dalle regole v1"))
            await appendLog(.warning, "\(asset.filename): saltato (escluso in v1).")
            return
        }

        guard asset.category == .photos else {
            let reason = asset.category == .videos
                ? "Motore Video disponibile in Milestone 4"
                : "Motore Live Photo disponibile in Milestone 5"
            await updateStatus(jobID, .skippedUnsupported(reason: reason))
            await appendLog(.info, "\(asset.filename): saltato (\(reason)).")
            return
        }

        let jobTempDir: URL
        do {
            jobTempDir = try await downloadManager.makeJobTemporaryDirectory(jobID: jobID)
        } catch {
            await updateStatus(jobID, .failed(message: error.localizedDescription))
            await appendLog(.error, "\(asset.filename): \(error.localizedDescription)")
            return
        }

        defer {
            try? FileManager.default.removeItem(at: jobTempDir)
        }

        do {
            try Task.checkCancellation()
            await updateStatus(jobID, .downloading(progress: 0))

            let progressGate = OSAllocatedUnfairLock<Double>(initialState: 0)
            let downloaded = try await downloadManager.downloadPrimaryPhoto(
                forAssetID: asset.id,
                into: jobTempDir,
                maxRetries: 2
            ) { progress in
                let shouldEmit = progressGate.withLock { last -> Bool in
                    if progress >= 1.0 || (progress - last) >= 0.05 {
                        last = progress
                        return true
                    }
                    return false
                }
                if shouldEmit {
                    Task { @MainActor in
                        updateStatus(jobID, .downloading(progress: progress))
                    }
                }
            }

            try Task.checkCancellation()
            await updateStatus(jobID, .compressing)

            let outputDirectory = jobTempDir.appendingPathComponent("output", isDirectory: true)
            let outcome = try await imageCompressor.compressPhoto(
                sourceURL: downloaded.fileURL,
                originalBytes: downloaded.fileSizeBytes,
                outputDirectory: outputDirectory,
                baseFilename: downloaded.originalFilename,
                profile: profile
            )

            switch outcome {
            case let .skippedBelowThreshold(originalBytes, candidateBytes, thresholdPercent):
                await updateStatus(
                    jobID,
                    .skippedAlreadyOptimized(
                        originalBytes: originalBytes,
                        candidateBytes: candidateBytes,
                        thresholdPercent: thresholdPercent
                    )
                )
                await appendLog(
                    .info,
                    "\(asset.filename): saltato (risparmio inferiore alla soglia del \(Int(thresholdPercent))%)."
                )

            case let .compressed(outputURL, originalBytes, compressedBytes):
                try Task.checkCancellation()
                await updateStatus(jobID, .committing)

                let commitResult = try await committer.commitCompressedPhoto(
                    compressedFileURL: outputURL,
                    suggestedFilename: outputURL.lastPathComponent,
                    originalAssetID: asset.id
                )

                await updateStatus(
                    jobID,
                    .succeeded(
                        newAssetID: commitResult.newAssetID,
                        originalBytes: originalBytes,
                        compressedBytes: compressedBytes,
                        restoredAlbumCount: commitResult.restoredAlbumCount,
                        readOnlySharedAlbums: commitResult.readOnlySharedAlbums
                    )
                )
                await recordPendingDeletion(asset.id)

                let savedStr = ByteCountFormatter.string(
                    fromByteCount: max(0, originalBytes - compressedBytes),
                    countStyle: .file
                )
                let albumNote = commitResult.restoredAlbumCount > 0
                    ? " · \(commitResult.restoredAlbumCount) album ripristinati"
                    : ""
                await appendLog(.success, "\(asset.filename): compresso (-\(savedStr)\(albumNote)).")

                if !commitResult.readOnlySharedAlbums.isEmpty {
                    let sharedList = commitResult.readOnlySharedAlbums.joined(separator: ", ")
                    await appendLog(
                        .warning,
                        "\(asset.filename): originale presente in Album Condiviso read-only (\(sharedList), non modificabile)."
                    )
                }
            }
        } catch is CancellationError {
            await updateStatus(jobID, .cancelled)
        } catch CloudDownloadError.modifiedAssetExcludedInV1 {
            await updateStatus(jobID, .skippedUnsupported(reason: "Asset modificato rilevato prima del download"))
            await appendLog(.warning, "\(asset.filename): saltato (modificato prima del download).")
        } catch {
            await updateStatus(jobID, .failed(message: error.localizedDescription))
            await appendLog(.error, "\(asset.filename): \(error.localizedDescription)")
        }
    }
}
