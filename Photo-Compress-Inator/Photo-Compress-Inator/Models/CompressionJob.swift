import Foundation

enum CompressionJobStatus: Equatable, Sendable {
    case queued
    case downloading(progress: Double)
    case compressing
    case committing
    case succeeded(
        newAssetID: String,
        originalBytes: Int64,
        compressedBytes: Int64,
        restoredAlbumCount: Int,
        readOnlySharedAlbums: [String]
    )
    case skippedAlreadyOptimized(
        originalBytes: Int64,
        candidateBytes: Int64,
        thresholdPercent: Double
    )
    case skippedUnsupported(reason: String)
    case failed(message: String)
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .queued, .downloading, .compressing, .committing:
            false
        case .succeeded, .skippedAlreadyOptimized, .skippedUnsupported, .failed, .cancelled:
            true
        }
    }
}

struct CompressionJob: Identifiable, Equatable, Sendable {
    let id: UUID
    let asset: ScannedAsset
    let profile: CompressionProfile
    var status: CompressionJobStatus
    var startedAt: Date?
    var finishedAt: Date?

    init(
        id: UUID = UUID(),
        asset: ScannedAsset,
        profile: CompressionProfile,
        status: CompressionJobStatus = .queued,
        startedAt: Date? = nil,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.asset = asset
        self.profile = profile
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

enum QueuePhase: Equatable, Sendable {
    case idle
    case running
    case completed
    case cancelled
}

enum BatchDeletionState: Equatable, Sendable {
    case idle
    case deleting
    case deleted(count: Int)
    case userCancelled
    case failed(message: String)
}

enum QueueLogLevel: String, Sendable {
    case info
    case success
    case warning
    case error
}

struct QueueLogEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let level: QueueLogLevel
    let message: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: QueueLogLevel,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}
