import Foundation
import os
import Photos

struct PhotoCommitResult: Sendable {
    let newAssetID: String
    let restoredAlbumCount: Int
    let readOnlySharedAlbums: [String]
}

enum LibraryCommitError: LocalizedError, Sendable {
    case missingCompressedFile
    case originalAssetNotFound(assetID: String)
    case missingCreatedAssetPlaceholder
    case postCreationVerificationFailed(expectedAssetID: String)
    case userCancelledDeletion
    case photoLibraryError(String)

    var errorDescription: String? {
        switch self {
        case .missingCompressedFile:
            "File compresso temporaneo mancante prima del salvataggio."
        case let .originalAssetNotFound(assetID):
            "Asset originale non più presente in libreria (\(assetID))."
        case .missingCreatedAssetPlaceholder:
            "PhotoKit non ha restituito il placeholder per il nuovo asset."
        case let .postCreationVerificationFailed(expectedAssetID):
            "Verifica post-creazione fallita: il nuovo asset (\(expectedAssetID)) non risulta in libreria."
        case .userCancelledDeletion:
            "Eliminazione annullata dall'utente."
        case let .photoLibraryError(message):
            "Errore libreria Foto: \(message)"
        }
    }
}

protocol LibraryCommitting: Sendable {
    func commitCompressedPhoto(
        compressedFileURL: URL,
        suggestedFilename: String,
        originalAssetID: String
    ) async throws -> PhotoCommitResult

    func batchDeleteOriginals(assetIDs: [String]) async throws -> Int
}

actor LibraryCommitter: LibraryCommitting {
    private let albumResolver: any AlbumResolving

    init(albumResolver: any AlbumResolving = AlbumResolver()) {
        self.albumResolver = albumResolver
    }

    func commitCompressedPhoto(
        compressedFileURL: URL,
        suggestedFilename: String,
        originalAssetID: String
    ) async throws -> PhotoCommitResult {
        try Task.checkCancellation()

        guard FileManager.default.fileExists(atPath: compressedFileURL.path) else {
            throw LibraryCommitError.missingCompressedFile
        }

        let resolvedAlbums = await albumResolver.resolveAlbums(forAssetID: originalAssetID)
        let editableAlbumIDs = resolvedAlbums.filter(\.isEditable).map(\.id)
        let readOnlySharedAlbums = resolvedAlbums.filter { !$0.isEditable }.map(\.title)

        let createdIDBox = OSAllocatedUnfairLock<String?>(initialState: nil)
        let originalFoundBox = OSAllocatedUnfairLock<Bool>(initialState: false)
        let restoredCountBox = OSAllocatedUnfairLock<Int>(initialState: 0)

        do {
            try await PHPhotoLibrary.shared().performChanges {
                guard let original = PHAsset.fetchAssets(withLocalIdentifiers: [originalAssetID], options: nil).firstObject else {
                    return
                }
                originalFoundBox.withLock { $0 = true }

                let request = PHAssetCreationRequest.forAsset()
                let resourceOptions = PHAssetResourceCreationOptions()
                resourceOptions.originalFilename = suggestedFilename
                resourceOptions.shouldMoveFile = false

                request.addResource(with: .photo, fileURL: compressedFileURL, options: resourceOptions)
                request.creationDate = original.creationDate
                request.location = original.location
                request.isFavorite = original.isFavorite

                guard let placeholder = request.placeholderForCreatedAsset else {
                    return
                }
                createdIDBox.withLock { $0 = placeholder.localIdentifier }

                if !editableAlbumIDs.isEmpty {
                    let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: editableAlbumIDs, options: nil)
                    var restoredCount = 0
                    for index in 0..<collections.count {
                        let collection = collections.object(at: index)
                        if collection.canPerform(.addContent),
                           let albumRequest = PHAssetCollectionChangeRequest(for: collection) {
                            albumRequest.addAssets([placeholder] as NSArray)
                            restoredCount += 1
                        }
                    }
                    let finalRestoredCount = restoredCount
                    restoredCountBox.withLock { $0 = finalRestoredCount }
                }
            }
        } catch {
            throw LibraryCommitError.photoLibraryError(error.localizedDescription)
        }

        guard originalFoundBox.withLock({ $0 }) else {
            throw LibraryCommitError.originalAssetNotFound(assetID: originalAssetID)
        }

        guard let newAssetID = createdIDBox.withLock({ $0 }) else {
            throw LibraryCommitError.missingCreatedAssetPlaceholder
        }

        let verified = PHAsset.fetchAssets(withLocalIdentifiers: [newAssetID], options: nil).firstObject != nil
        guard verified else {
            throw LibraryCommitError.postCreationVerificationFailed(expectedAssetID: newAssetID)
        }

        return PhotoCommitResult(
            newAssetID: newAssetID,
            restoredAlbumCount: restoredCountBox.withLock { $0 },
            readOnlySharedAlbums: readOnlySharedAlbums
        )
    }

    func batchDeleteOriginals(assetIDs: [String]) async throws -> Int {
        var seen = Set<String>()
        let uniqueIDs = assetIDs.filter { seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else { return 0 }

        let deletedCountBox = OSAllocatedUnfairLock<Int>(initialState: 0)

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: uniqueIDs, options: nil)
                guard assetsToDelete.count > 0 else { return }
                deletedCountBox.withLock { $0 = assetsToDelete.count }
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }
        } catch {
            let nsError = error as NSError
            if (nsError.domain == PHPhotosErrorDomain && nsError.code == PHPhotosError.userCancelled.rawValue) ||
                (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.userCancelled.rawValue) {
                throw LibraryCommitError.userCancelledDeletion
            }
            throw LibraryCommitError.photoLibraryError(error.localizedDescription)
        }

        return deletedCountBox.withLock { $0 }
    }
}
