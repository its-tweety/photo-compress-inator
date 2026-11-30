import Foundation

struct AutoSelectionRule: Equatable, Hashable, Codable, Sendable {
    var includePhotos: Bool = true
    /// Soglia minima in MB decimali (1 MB = 1_000_000 byte, coerente con `ByteCountFormatter` `.file`).
    var minPhotoSizeMB: Double = 5.0

    var includeLivePhotos: Bool = true
    var minLivePhotoSizeMB: Double = 10.0

    var includeVideos: Bool = true
    var minVideoSizeMB: Double = 50.0

    static let defaultRule = AutoSelectionRule()

    var hasAnyCategoryEnabled: Bool {
        includePhotos || includeLivePhotos || includeVideos
    }

    func isEnabled(for category: MediaCategory) -> Bool {
        switch category {
        case .photos: includePhotos
        case .livePhotos: includeLivePhotos
        case .videos: includeVideos
        }
    }

    func minSizeMB(for category: MediaCategory) -> Double {
        switch category {
        case .photos: minPhotoSizeMB
        case .livePhotos: minLivePhotoSizeMB
        case .videos: minVideoSizeMB
        }
    }

    func minBytes(for category: MediaCategory) -> Int64 {
        Int64((max(0, minSizeMB(for: category)) * 1_000_000).rounded())
    }

    /// Verifica se un asset rientra nei criteri automatici.
    /// Invariante v1: gli asset esclusi (`isEdited || isSlowMo`) non vengono MAI selezionati.
    func matches(_ asset: ScannedAsset) -> Bool {
        guard !asset.isExcludedInV1 else { return false }
        guard isEnabled(for: asset.category) else { return false }
        return asset.estimatedFileSize >= minBytes(for: asset.category)
    }
}
