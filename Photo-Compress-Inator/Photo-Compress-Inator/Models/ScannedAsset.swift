import Foundation

struct ScannedAsset: Identifiable, Hashable, Sendable {
    /// Identificatore univoco `PHAsset.localIdentifier` (usato nelle milestone successive per lookup on-demand).
    let id: String
    let filename: String
    let category: MediaCategory
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    /// Durata in secondi (0 per foto statiche; > 0 per video e ove disponibile per Live Photo).
    let duration: TimeInterval
    /// Dimensione in byte (da KVC `"fileSize"` oppure fallback euristico).
    let estimatedFileSize: Int64
    /// `true` se `estimatedFileSize` è stato stimato via fallback (KVC ha restituito 0).
    let isSizeEstimated: Bool
    /// `true` se tutte le risorse principali dell'asset sono presenti localmente sul Mac.
    let isLocallyAvailable: Bool
    /// Esclusione v1: asset modificato non distruttivamente (`.adjustmentData`, `.fullSizePhoto`, `.fullSizeVideo`).
    let isEdited: Bool
    /// Esclusione v1: video Slo-Mo (`mediaType == .video && mediaSubtypes.contains(.videoHighFrameRate)`).
    let isSlowMo: Bool
    let isFavorite: Bool

    /// Indica se l'asset va saltato in v1 (progettato per evolvere in policy v2).
    var isExcludedInV1: Bool {
        isEdited || isSlowMo
    }

    /// Chiave non opzionale per `KeyPathComparator` in SwiftUI `Table`.
    var sortableCreationDate: Date {
        creationDate ?? .distantPast
    }

    /// Chiave di ordinamento deterministica per la colonna Stato:
    /// 0 = Escluso (Modificato/Slo-Mo), 1 = Solo iCloud, 2 = Locale idoneo.
    var statusSortRank: Int {
        if isExcludedInV1 { return 0 }
        return isLocallyAvailable ? 2 : 1
    }

    var resolutionLabel: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    var formattedDuration: String? {
        guard category == .videos, duration > 0 else { return nil }
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
