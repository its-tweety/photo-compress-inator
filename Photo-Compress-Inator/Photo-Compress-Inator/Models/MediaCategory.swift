import Foundation

enum MediaCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case photos
    case livePhotos
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photos: "Foto"
        case .livePhotos: "Live Photo"
        case .videos: "Video"
        }
    }

    var systemImage: String {
        switch self {
        case .photos: "photo"
        case .livePhotos: "livephoto"
        case .videos: "video"
        }
    }
}

struct CategorySummary: Hashable, Sendable {
    let category: MediaCategory
    var totalCount: Int
    var excludedCount: Int
    var totalBytes: Int64
    var hasEstimatedSizes: Bool

    var eligibleCount: Int {
        max(0, totalCount - excludedCount)
    }

    static func empty(for category: MediaCategory) -> CategorySummary {
        CategorySummary(
            category: category,
            totalCount: 0,
            excludedCount: 0,
            totalBytes: 0,
            hasEstimatedSizes: false
        )
    }
}
