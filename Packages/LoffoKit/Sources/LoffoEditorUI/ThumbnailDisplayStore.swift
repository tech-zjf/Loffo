import AppKit
import ImageIO
import LoffoDomain
import LoffoProcessing

/// A decoded bitmap is shared only while at least one presentation uses this prepared thumbnail.
@MainActor public final class ThumbnailDisplayStore {
    public static let maximumResidentBytes = 128 * 1_024 * 1_024

    @MainActor final class Entry: ObservableObject {
        enum State {
            case loading
            case ready(CGImage)
            case failed(String)
        }

        let thumbnail: PreviewThumbnail
        @Published fileprivate(set) var state = State.loading
        fileprivate var subscribers = 1
        fileprivate var residentPermit: WorkPermit?
        fileprivate(set) var work: Task<Void, Never>?

        init(_ thumbnail: PreviewThumbnail) { self.thumbnail = thumbnail }
    }

    private let admission: WorkAdmission
    private let residentAdmission: WorkAdmission
    private var entries: [ObjectIdentifier: Entry] = [:]

    public init(
        admission: WorkAdmission,
        residentAdmission: WorkAdmission = WorkAdmission(
            maximumJobs: 64, maximumBytes: maximumResidentBytes)
    ) {
        self.admission = admission
        self.residentAdmission = residentAdmission
    }
    public var entryCount: Int { entries.count }
    public var decodedBytes: Int {
        entries.values.reduce(0) { bytes, entry in
            guard case .ready(let image) = entry.state else { return bytes }
            return bytes + image.bytesPerRow * image.height
        }
    }

    func acquire(_ thumbnail: PreviewThumbnail) -> Entry {
        if let active = entries[thumbnail.id] {
            active.subscribers += 1
            return active
        }
        let entry = Entry(thumbnail)
        entries[thumbnail.id] = entry
        entry.work = Task { [weak entry, admission, residentAdmission] in
            var residentPermit: WorkPermit?
            do {
                let bytes = try await admission.run(bytes: 0) {
                    try Self.workingBytes(for: thumbnail.data)
                }
                residentPermit = try await residentAdmission.acquire(bytes: bytes)
                try Task.checkCancellation()
                let image = try await admission.run(bytes: bytes) {
                    try Self.decode(thumbnail.data)
                }
                try Task.checkCancellation()
                entry?.residentPermit = residentPermit
                residentPermit = nil
                entry?.state = .ready(image)
            } catch {
                if let residentPermit { await residentPermit.release() }
                if !Task.isCancelled { entry?.state = .failed(error.localizedDescription) }
            }
            entry?.work = nil
        }
        return entry
    }

    func release(_ entry: Entry) {
        guard entries[entry.thumbnail.id] === entry else { return }
        entry.subscribers -= 1
        if entry.subscribers == 0 {
            entries.removeValue(forKey: entry.thumbnail.id)
            entry.work?.cancel()
            if let residentPermit = entry.residentPermit {
                entry.residentPermit = nil
                Task { await residentPermit.release() }
            }
            entry.state = .loading
        }
    }

    private nonisolated static func source(_ data: Data) throws -> CGImageSource {
        guard data.count <= PDFPreviewLimits.maximumTotalThumbnailBytes,
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetType(source) as String? == "public.png"
        else { throw ImagePreviewFailure.invalidImage }
        return source
    }

    private nonisolated static func workingBytes(for data: Data) throws -> Int {
        let source = try source(data)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImagePreviewFailure.invalidImage }
        let allowed = 1...ImagePreviewLimits.maximumThumbnailDimension
        guard allowed.contains(width), allowed.contains(height) else {
            throw ImagePreviewFailure.dimensionsExceeded
        }
        // Prepared PNGs can be 16-bit RGBA. Include row alignment and the encoded input in admission.
        let alignedRowBytes = (width * 8 + 63) / 64 * 64
        return data.count + alignedRowBytes * height
    }

    private nonisolated static func decode(_ data: Data) throws -> CGImage {
        let source = try source(data)
        guard
            let image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw ImagePreviewFailure.invalidImage }
        return image
    }
}
