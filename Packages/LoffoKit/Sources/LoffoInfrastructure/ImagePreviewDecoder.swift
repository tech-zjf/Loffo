import CoreGraphics
import Foundation
import ImageIO
import LoffoDomain

enum ImagePreviewDecoder {
    static func decode(
        _ data: Data, isCancelled: @Sendable () -> Bool = { false }
    ) throws -> ImagePreview {
        try checkCancellation(isCancelled)
        guard data.count <= ImagePreviewLimits.maximumFileBytes else {
            throw ImagePreviewFailure.fileTooLarge
        }
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData,
                [
                    kCGImageSourceShouldCache: false
                ] as CFDictionary)
        else {
            throw ImagePreviewFailure.invalidImage
        }
        try checkCancellation(isCancelled)
        guard let type = CGImageSourceGetType(source) else {
            throw ImagePreviewFailure.unsupportedFormat
        }
        let supportedTypes = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
        guard supportedTypes.contains(type as String) else {
            throw ImagePreviewFailure.unsupportedFormat
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0, height > 0
        else {
            throw ImagePreviewFailure.invalidImage
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixelCount <= ImagePreviewLimits.maximumSourcePixels else {
            throw ImagePreviewFailure.dimensionsExceeded
        }
        try checkCancellation(isCancelled)
        guard
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: ImagePreviewLimits.maximumThumbnailDimension,
                ] as CFDictionary)
        else {
            throw ImagePreviewFailure.invalidImage
        }
        try checkCancellation(isCancelled)
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil)
        else {
            throw ImagePreviewFailure.invalidImage
        }
        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ImagePreviewFailure.invalidImage
        }
        try checkCancellation(isCancelled)
        guard encoded.length <= ImagePreviewLimits.maximumThumbnailBytes else {
            throw ImagePreviewFailure.thumbnailTooLarge
        }
        return ImagePreview(
            thumbnailData: encoded as Data, pixelWidth: width, pixelHeight: height,
            frameCount: max(1, CGImageSourceGetCount(source)))
    }

    private static func checkCancellation(_ isCancelled: @Sendable () -> Bool) throws {
        if isCancelled() { throw CancellationError() }
    }
}
