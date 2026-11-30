import Foundation

struct ResolvedAlbum: Identifiable, Hashable, Sendable {
    /// `PHAssetCollection.localIdentifier` (riutilizzato da `LibraryCommitter` in Milestone 3).
    let id: String
    let title: String
    /// `true` se `collection.canPerform(.addContent)` — album utente modificabile in cui reinserire il nuovo asset.
    let isEditable: Bool
    /// `true` se `collection.assetCollectionSubtype == .albumCloudShared`.
    let isSharedAlbum: Bool
}
