import Foundation
import Photos

protocol AlbumResolving: Sendable {
    func resolveAlbums(forAssetID assetID: String) async -> [ResolvedAlbum]
}

actor AlbumResolver: AlbumResolving {
    func resolveAlbums(forAssetID assetID: String) async -> [ResolvedAlbum] {
        if Task.isCancelled { return [] }

        return autoreleasepool {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
                return []
            }

            let collections = PHAssetCollection.fetchAssetCollectionsContaining(
                asset,
                with: .album,
                options: nil
            )

            var resolved: [ResolvedAlbum] = []
            resolved.reserveCapacity(collections.count)

            for index in 0..<collections.count {
                if Task.isCancelled { return [] }
                let collection = collections.object(at: index)
                let isEditable = collection.canPerform(.addContent)
                let isShared = collection.assetCollectionSubtype == .albumCloudShared
                let trimmedTitle = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (trimmedTitle?.isEmpty == false ? trimmedTitle : nil) ?? "Album senza nome"

                resolved.append(
                    ResolvedAlbum(
                        id: collection.localIdentifier,
                        title: title,
                        isEditable: isEditable,
                        isSharedAlbum: isShared
                    )
                )
            }

            return resolved.sorted { lhs, rhs in
                if lhs.isEditable != rhs.isEditable {
                    return lhs.isEditable && !rhs.isEditable
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }
}
