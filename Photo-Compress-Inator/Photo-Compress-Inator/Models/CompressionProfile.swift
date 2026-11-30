import Foundation

enum CompressionPreset: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case conservative
    case aggressive
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .conservative: "Conservativo"
        case .aggressive: "Aggressivo"
        case .custom: "Personalizzato"
        }
    }
}

enum LivePhotoCompressionMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case keepLive
    case convertToStaticPhoto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepLive: "Mantieni Live Photo"
        case .convertToStaticPhoto: "Converti in foto statica HEIC"
        }
    }
}

enum VideoCompressionCodec: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case hevc
    case h264

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hevc: "HEVC (H.265)"
        case .h264: "H.264 (fallback)"
        }
    }
}

enum VideoMaxResolution: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case original
    case p1080

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Originale"
        case .p1080: "Max 1080p"
        }
    }
}

struct CompressionProfile: Equatable, Hashable, Codable, Sendable {
    var preset: CompressionPreset
    /// Qualità HEIC tra 0.50 e 0.95 (Conservativo: 0.85, Aggressivo: 0.70).
    var photoQuality: Double
    /// Lato lungo massimo in pixel (`nil` = risoluzione originale; Aggressivo: `2560`).
    var photoMaxLongEdge: Int?
    var livePhotoMode: LivePhotoCompressionMode
    var videoCodec: VideoCompressionCodec
    var videoMaxResolution: VideoMaxResolution
    /// Soglia minima percentuale anti-gonfiamento (default 10%).
    var minimumSavingsPercent: Double

    static let conservative = CompressionProfile(
        preset: .conservative,
        photoQuality: 0.85,
        photoMaxLongEdge: nil,
        livePhotoMode: .keepLive,
        videoCodec: .hevc,
        videoMaxResolution: .original,
        minimumSavingsPercent: 10.0
    )

    static let aggressive = CompressionProfile(
        preset: .aggressive,
        photoQuality: 0.70,
        photoMaxLongEdge: 2560,
        livePhotoMode: .convertToStaticPhoto,
        videoCodec: .hevc,
        videoMaxResolution: .p1080,
        minimumSavingsPercent: 10.0
    )

    /// Descrizione compatta del trattamento applicato nella `ReviewSheetView`.
    func actionSummary(for category: MediaCategory) -> String {
        let qualityPct = Int((photoQuality * 100).rounded())
        let photoRes = photoMaxLongEdge.map { "max \($0)px" } ?? "originale"

        switch category {
        case .photos:
            return "HEIC \(qualityPct)% · \(photoRes)"
        case .livePhotos:
            switch livePhotoMode {
            case .keepLive:
                return "Mantieni Live · HEIC \(qualityPct)% + \(videoCodec == .hevc ? "HEVC" : "H.264")"
            case .convertToStaticPhoto:
                return "Converti in HEIC statico \(qualityPct)% · \(photoRes)"
            }
        case .videos:
            let codecLabel = videoCodec == .hevc ? "HEVC" : "H.264"
            return "\(codecLabel) · \(videoMaxResolution.title)"
        }
    }

    mutating func applyPreset(_ newPreset: CompressionPreset) {
        let currentSavings = minimumSavingsPercent
        switch newPreset {
        case .conservative:
            self = .conservative
            self.minimumSavingsPercent = currentSavings
        case .aggressive:
            self = .aggressive
            self.minimumSavingsPercent = currentSavings
        case .custom:
            self.preset = .custom
        }
    }
}
