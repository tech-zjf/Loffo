import CoreGraphics
import Foundation
import ImageIO
import LoffoDomain

enum PDFPreviewDecoder {
    static func decode(_ data: Data) throws -> PDFPreview {
        guard data.count <= PDFPreviewLimits.maximumFileBytes else {
            throw PDFPreviewFailure.fileTooLarge
        }
        guard let provider = CGDataProvider(data: data as CFData),
            let document = CGPDFDocument(provider)
        else { throw PDFPreviewFailure.invalidDocument }
        guard !document.isEncrypted else { throw PDFPreviewFailure.encryptedDocument }
        let pageCount = document.numberOfPages
        guard pageCount > 0 else { throw PDFPreviewFailure.invalidDocument }
        guard pageCount <= PDFPreviewLimits.maximumPages else { throw PDFPreviewFailure.tooManyPages }

        var pages: [PDFPagePreview] = []
        pages.reserveCapacity(min(pageCount, PDFPreviewLimits.maximumRenderedPages))
        var totalBytes = 0
        for pageNumber in 1...min(pageCount, PDFPreviewLimits.maximumRenderedPages) {
            guard !Task.isCancelled else { throw CancellationError() }
            guard let page = document.page(at: pageNumber) else {
                throw PDFPreviewFailure.invalidDocument
            }
            let preview = try render(page, number: pageNumber)
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(preview.thumbnailData.count)
            guard !overflow, nextTotal <= PDFPreviewLimits.maximumTotalThumbnailBytes else {
                throw PDFPreviewFailure.previewTooLarge
            }
            totalBytes = nextTotal
            pages.append(preview)
        }
        return PDFPreview(pages: pages, pageCount: pageCount)
    }

    private static func render(_ page: CGPDFPage, number: Int) throws -> PDFPagePreview {
        let bounds = page.getBoxRect(.cropBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
            bounds.width <= 1_000_000, bounds.height <= 1_000_000
        else { throw PDFPreviewFailure.pageDimensionsExceeded }

        let scale = min(
            1, CGFloat(PDFPreviewLimits.maximumPageDimension) / max(bounds.width, bounds.height))
        // getDrawingTransform applies the PDF page rotation. Size the destination in that same space.
        let swapsAxes = page.rotationAngle % 180 != 0
        let displayedWidth = swapsAxes ? bounds.height : bounds.width
        let displayedHeight = swapsAxes ? bounds.width : bounds.height
        let width = max(1, Int((displayedWidth * scale).rounded(.up)))
        let height = max(1, Int((displayedHeight * scale).rounded(.up)))
        guard width <= PDFPreviewLimits.maximumPageDimension,
            height <= PDFPreviewLimits.maximumPageDimension
        else { throw PDFPreviewFailure.pageDimensionsExceeded }

        var imageData = Data()
        try autoreleasepool {
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw PDFPreviewFailure.invalidDocument }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.setShouldAntialias(true)
            context.concatenate(
                page.getDrawingTransform(
                    .cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height),
                    rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            guard let image = context.makeImage() else { throw PDFPreviewFailure.invalidDocument }
            let output = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    output, "public.png" as CFString, 1, nil)
            else { throw PDFPreviewFailure.invalidDocument }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw PDFPreviewFailure.invalidDocument
            }
            imageData = output as Data
        }
        return PDFPagePreview(
            pageNumber: number, thumbnailData: imageData, pixelWidth: width, pixelHeight: height)
    }
}
