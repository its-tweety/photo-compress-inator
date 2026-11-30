import Foundation

enum ReviewSource: Equatable, Sendable {
    case manual
    case automatic(AutoSelectionRule)

    var title: String {
        switch self {
        case .manual: "Selezione manuale"
        case .automatic: "Selezione automatica"
        }
    }
}

struct ReviewSession: Identifiable, Sendable {
    let id: UUID
    let source: ReviewSource
    /// Solo asset idonei (`!isExcludedInV1`), ordinati per dimensione decrescente.
    let candidates: [ScannedAsset]

    init(id: UUID = UUID(), source: ReviewSource, candidates: [ScannedAsset]) {
        self.id = id
        self.source = source
        self.candidates = candidates
            .filter { !$0.isExcludedInV1 }
            .sorted { $0.estimatedFileSize > $1.estimatedFileSize }
    }
}
