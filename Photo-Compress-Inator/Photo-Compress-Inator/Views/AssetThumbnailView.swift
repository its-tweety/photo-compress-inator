import CoreGraphics
import Foundation
import SwiftUI

struct AssetThumbnailView: View {
    let assetID: String
    let category: MediaCategory
    let quality: ThumbnailQuality
    let thumbnailService: any ThumbnailProviding
    var contentMode: ContentMode = .fill

    @State private var image: CGImage?
    @State private var isLoading = false

    private var taskKey: ThumbnailTaskKey {
        ThumbnailTaskKey(assetID: assetID, quality: quality)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        if isLoading && quality == .inspectorPreview {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: category.systemImage)
                                .font(quality == .inspectorPreview ? .title : .caption)
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .clipped()
        .task(id: taskKey) {
            image = nil
            isLoading = true
            let fetched = await thumbnailService.thumbnail(for: assetID, quality: quality)
            guard !Task.isCancelled else { return }
            image = fetched
            isLoading = false
        }
    }
}

private struct ThumbnailTaskKey: Hashable {
    let assetID: String
    let quality: ThumbnailQuality
}
