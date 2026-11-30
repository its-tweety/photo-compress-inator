import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageCompressionOutcome: Sendable {
    case compressed(outputURL: URL, originalBytes: Int64, compressedBytes: Int64)
    case skippedBelowThreshold(originalBytes: Int64, candidateBytes: Int64, thresholdPercent: Double)
}

enum ImageCompressionError: LocalizedError, Sendable {
    case unableToOpenSource
    case unableToCreateDestination
    case finalizationFailed
    case invalidOutputFile

    var errorDescription: String? {
        switch self {
        case .unableToOpenSource:
            "Impossibile aprire l'immagine sorgente."
        case .unableToCreateDestination:
            "Impossibile creare il file di destinazione HEIC."
        case .finalizationFailed:
            "Finalizzazione della codifica HEIC non riuscita."
        case .invalidOutputFile:
            "Il file HEIC generato non è valido o è vuoto."
        }
    }
}

protocol ImageCompressing: Sendable {
    func compressPhoto(
        sourceURL: URL,
        originalBytes: Int64,
        outputDirectory: URL,
        baseFilename: String,
        profile: CompressionProfile
    ) async throws -> ImageCompressionOutcome
}

struct ImageCompressor: ImageCompressing, Sendable {
    func compressPhoto(
        sourceURL: URL,
        originalBytes: Int64,
        outputDirectory: URL,
        baseFilename: String,
        profile: CompressionProfile
    ) async throws -> ImageCompressionOutcome {
        try await Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try autoreleasepool {
                try Self.performCompression(
                    sourceURL: sourceURL,
                    originalBytes: originalBytes,
                    outputDirectory: outputDirectory,
                    baseFilename: baseFilename,
                    profile: profile
                )
            }
        }.value
    }

    private static func performCompression(
        sourceURL: URL,
        originalBytes: Int64,
        outputDirectory: URL,
        baseFilename: String,
        profile: CompressionProfile
    ) throws -> ImageCompressionOutcome {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let stem = (baseFilename as NSString).deletingPathExtension
        let safeStem = stem.isEmpty ? "photo" : stem
        let outputURL = outputDirectory.appendingPathComponent("\(safeStem).heic", isDirectory: false)
        try? FileManager.default.removeItem(at: outputURL)

        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw ImageCompressionError.unableToOpenSource
        }

        let sourceProperties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let pixelWidth = (sourceProperties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (sourceProperties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxLongEdge = profile.photoMaxLongEdge
        let needsResize = maxLongEdge.map { max(pixelWidth, pixelHeight) > $0 } ?? false

        let primarySucceeded = writeHEICFromSource(
            source: source,
            outputURL: outputURL,
            quality: profile.photoQuality,
            maxLongEdge: needsResize ? maxLongEdge : nil
        )

        if !primarySucceeded {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: outputURL)
            try writeHEICWithFallbackDecode(
                source: source,
                sourceProperties: sourceProperties,
                outputURL: outputURL,
                quality: profile.photoQuality,
                maxLongEdge: needsResize ? maxLongEdge : nil
            )
        }

        try Task.checkCancellation()

        let outputValues = try? outputURL.resourceValues(forKeys: [.fileSizeKey])
        let compressedBytes = Int64(outputValues?.fileSize ?? 0)
        guard compressedBytes > 0 else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ImageCompressionError.invalidOutputFile
        }

        let sourceDiskBytes = Int64((try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let effectiveOriginalBytes = originalBytes > 0 ? originalBytes : sourceDiskBytes

        if effectiveOriginalBytes > 0 {
            let savedBytes = effectiveOriginalBytes - compressedBytes
            let savingsPercent = (Double(savedBytes) / Double(effectiveOriginalBytes)) * 100.0
            if savedBytes <= 0 || savingsPercent < profile.minimumSavingsPercent {
                try? FileManager.default.removeItem(at: outputURL)
                return .skippedBelowThreshold(
                    originalBytes: effectiveOriginalBytes,
                    candidateBytes: compressedBytes,
                    thresholdPercent: profile.minimumSavingsPercent
                )
            }
        }

        return .compressed(
            outputURL: outputURL,
            originalBytes: effectiveOriginalBytes,
            compressedBytes: compressedBytes
        )
    }

    private static func writeHEICFromSource(
        source: CGImageSource,
        outputURL: URL,
        quality: Double,
        maxLongEdge: Int?
    ) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }

        var options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationOptimizeColorForSharing: false
        ]
        if let maxLongEdge {
            options[kCGImageDestinationImageMaxPixelSize] = maxLongEdge
        }

        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private static func writeHEICWithFallbackDecode(
        source: CGImageSource,
        sourceProperties: [CFString: Any],
        outputURL: URL,
        quality: Double,
        maxLongEdge: Int?
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageCompressionError.unableToCreateDestination
        }

        let cgImage: CGImage
        var mergedOptions = sourceProperties
        mergedOptions.removeValue(forKey: kCGImagePropertyPixelWidth)
        mergedOptions.removeValue(forKey: kCGImagePropertyPixelHeight)

        if let maxLongEdge {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                throw ImageCompressionError.unableToOpenSource
            }
            cgImage = thumb
            mergedOptions[kCGImagePropertyOrientation] = 1
            if var tiff = mergedOptions[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
                mergedOptions[kCGImagePropertyTIFFDictionary] = tiff
            }
        } else {
            let decodeOptions: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let fullImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
                throw ImageCompressionError.unableToOpenSource
            }
            cgImage = fullImage
        }

        mergedOptions[kCGImageDestinationLossyCompressionQuality] = quality
        mergedOptions[kCGImageDestinationOptimizeColorForSharing] = false

        CGImageDestinationAddImage(destination, cgImage, mergedOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageCompressionError.finalizationFailed
        }
    }
}
