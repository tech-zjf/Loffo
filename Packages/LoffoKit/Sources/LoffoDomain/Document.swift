import Foundation

public struct TextSnapshot: Sendable, Equatable {
    public let url: URL
    public let version: UInt64
    public let text: String
    public let byteCount: Int

    public init(url: URL, version: UInt64, text: String) {
        self.url = url
        self.version = version
        self.text = text
        self.byteCount = text.utf8.count
    }
}

/// A bounded, immutable still-image preview. `thumbnailData` is a PNG thumbnail, never source bytes.
public struct ImagePreview: Sendable, Equatable {
    public let thumbnailData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let frameCount: Int

    public init(thumbnailData: Data, pixelWidth: Int, pixelHeight: Int, frameCount: Int = 1) {
        self.thumbnailData = thumbnailData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frameCount = frameCount
    }
}

public struct PDFPagePreview: Sendable, Equatable {
    public let pageNumber: Int
    public let thumbnailData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(pageNumber: Int, thumbnailData: Data, pixelWidth: Int, pixelHeight: Int) {
        self.pageNumber = pageNumber
        self.thumbnailData = thumbnailData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct PDFPreview: Sendable, Equatable {
    public let pages: [PDFPagePreview]
    public let pageCount: Int

    public init(pages: [PDFPagePreview], pageCount: Int) {
        self.pages = pages
        self.pageCount = pageCount
    }
}

public enum ImagePreviewLimits {
    public static let maximumFileBytes = 16 * 1_024 * 1_024
    public static let maximumSourcePixels = 100_000_000
    public static let maximumThumbnailDimension = 1_600
    public static let maximumThumbnailBytes = 8 * 1_024 * 1_024
}

public enum PDFPreviewLimits {
    public static let maximumFileBytes = 32 * 1_024 * 1_024
    public static let maximumPages = 1_000
    public static let maximumRenderedPages = 12
    public static let maximumPageDimension = 1_400
    public static let maximumTotalThumbnailBytes = 16 * 1_024 * 1_024
    public static let maximumWorkingBytes =
        maximumFileBytes + maximumTotalThumbnailBytes
        + maximumPageDimension * maximumPageDimension * 4
}

public enum VideoPreviewLimits {
    public static let maximumActiveSessions = 4
    public static let maximumPendingRequestsPerSession = 8
    public static let maximumFrameDimension = 4_096.0
    public static let maximumFramePixels = 8_294_400.0

    public static func supportsFrame(width: Double, height: Double) -> Bool {
        width.isFinite && height.isFinite && width > 0 && height > 0
            && width <= maximumFrameDimension && height <= maximumFrameDimension
            && width * height <= maximumFramePixels
    }
}

public enum PreviewMediaKind: Sendable, Equatable {
    case image, pdf, video

    public static func classify(path: String) -> PreviewMediaKind? {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "heic", "heif", "webp": .image
        case "pdf": .pdf
        case "mp4", "m4v", "mov": .video
        default: nil
        }
    }
}

public enum PDFPreviewFailure: Error, Sendable, Equatable, LocalizedError {
    case unsupportedFormat, invalidDocument, encryptedDocument, tooManyPages
    case pageDimensionsExceeded, previewTooLarge, fileTooLarge

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: DomainStrings.text("This document format is not supported for preview.")
        case .invalidDocument: DomainStrings.text("This PDF is damaged or has no readable pages.")
        case .encryptedDocument: DomainStrings.text("Password-protected PDFs cannot be previewed.")
        case .tooManyPages: DomainStrings.text("This PDF exceeds the 1,000-page preview limit.")
        case .pageDimensionsExceeded: DomainStrings.text("A PDF page exceeds the preview dimensions limit.")
        case .previewTooLarge: DomainStrings.text("The generated PDF preview exceeds its memory budget.")
        case .fileTooLarge: DomainStrings.text("The PDF exceeds the 32 MB preview limit.")
        }
    }
}

public enum VideoPreviewFailure: Error, Sendable, Equatable, LocalizedError {
    case unsupportedFormat, noVideoTrack, dimensionsExceeded, tooManySessions
    case tooManyPendingRequests, sessionClosed
    case invalidRange, sourceChanged
    case providerUnavailable

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: DomainStrings.text("This video format is not supported for preview.")
        case .noVideoTrack: DomainStrings.text("This file does not contain a video track.")
        case .dimensionsExceeded: DomainStrings.text("The video resolution exceeds the preview limit.")
        case .tooManySessions: DomainStrings.text("Too many video previews are already open.")
        case .tooManyPendingRequests: DomainStrings.text("Too many video data requests are pending.")
        case .sessionClosed: DomainStrings.text("The video preview session has ended.")
        case .invalidRange: DomainStrings.text("The video requested an invalid range of file data.")
        case .sourceChanged: DomainStrings.text("The video file changed during preview.")
        case .providerUnavailable: DomainStrings.text("Video preview is unavailable.")
        }
    }
}

public enum ImagePreviewFailure: Error, Sendable, Equatable, LocalizedError {
    case unsupportedFormat, invalidImage, dimensionsExceeded, thumbnailTooLarge, fileTooLarge

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: DomainStrings.text("This image format is not supported for preview.")
        case .invalidImage: DomainStrings.text("This image is damaged or has no decodable first frame.")
        case .dimensionsExceeded: DomainStrings.text("The image dimensions exceed the preview limit.")
        case .thumbnailTooLarge: DomainStrings.text("The generated image preview exceeds its memory budget.")
        case .fileTooLarge: DomainStrings.text("The image file exceeds the 16 MB preview limit.")
        }
    }
}

public struct ProjectFile: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public let changeKind: FileChangeKind?
    public let hasModeChange: Bool
    public let hasUnsupportedGitType: Bool
    public init(
        path: String, changeKind: FileChangeKind? = nil, hasModeChange: Bool = false,
        hasUnsupportedGitType: Bool = false
    ) {
        self.path = path
        self.changeKind = changeKind
        self.hasModeChange = hasModeChange
        self.hasUnsupportedGitType = hasUnsupportedGitType
    }
}

public enum FileChangeKind: Sendable, Hashable {
    case untracked
    case added
    case modified
    case deleted
    case renamed
    case conflicted

    public var marker: String {
        switch self {
        case .untracked: "U"
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .conflicted: "C"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .untracked: "Untracked"
        case .added: "Added"
        case .modified: "Modified"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .conflicted: "Conflicted"
        }
    }
}

public enum FileListingIssue: Sendable, Equatable {
    case gitListingFailed
}

public struct FileListing: Sendable {
    public let files: [ProjectFile]
    public let isLimited: Bool
    public let usesGitIgnore: Bool
    /// Full captured commit ID for a changes listing, when the provider supports Git revisions.
    public let revision: String?
    public let issue: FileListingIssue?
    public init(
        files: [ProjectFile], isLimited: Bool, usesGitIgnore: Bool, revision: String? = nil,
        issue: FileListingIssue? = nil
    ) {
        self.files = files
        self.isLimited = isLimited
        self.usesGitIgnore = usesGitIgnore
        self.revision = revision
        self.issue = issue
    }
}

/// Identifies the opened workspace directory for a single running application session.
/// It is intentionally process-local and must not be persisted as a document identity.
public struct WorkspaceRootIdentity: Sendable, Hashable {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

public enum WorkspaceFailure: Error, Sendable, LocalizedError {
    case tooLarge, binary, invalidEncoding, workspaceRootChanged, workspaceRootChangedWhileOpening
    case workspaceRootTemporarilyUnavailable
    case unavailable(String)
    case unsupportedComparison(String)
    case unsupportedAttribute(String)
    public var errorDescription: String? {
        switch self {
        case .tooLarge: DomainStrings.text("This file exceeds the prototype's 2 MB reading limit.")
        case .binary:
            DomainStrings.text("This is a binary file. Image and binary previews are not available yet.")
        case .invalidEncoding:
            DomainStrings.text("This file is not valid UTF-8. Its contents have not been modified.")
        case .workspaceRootChanged:
            DomainStrings.text("The opened folder changed after it was selected.")
        case .workspaceRootChangedWhileOpening:
            DomainStrings.text("The opened folder changed while it was being opened.")
        case .workspaceRootTemporarilyUnavailable:
            DomainStrings.text("The opened folder is no longer available.")
        case .unavailable(let reason), .unsupportedComparison(let reason): DomainStrings.text(reason)
        case .unsupportedAttribute(let attribute):
            String(
                format: DomainStrings.text(
                    "This file uses %@. Reading is available; exact comparison is not supported by this prototype."
                ), attribute)
        }
    }
}

public enum SyntaxKind: Sendable, Hashable {
    case keyword, string, comment, number, type, importPath, functionCall, constructor, parameter
    case property, constant, heading, markup, link, code
}
public struct SyntaxSpan: Sendable {
    public let range: NSRange
    public let kind: SyntaxKind
    public init(range: NSRange, kind: SyntaxKind) {
        self.range = range
        self.kind = kind
    }
}

public struct SyntaxHighlights: Sendable {
    public let spans: [SyntaxSpan]
    public let isLimited: Bool
    public init(spans: [SyntaxSpan], isLimited: Bool) {
        self.spans = spans
        self.isLimited = isLimited
    }
}

public protocol SyntaxProviding: Sendable {
    func highlights(for snapshot: TextSnapshot) async -> [SyntaxSpan]
    func highlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights
    /// A transient input must not be retained for incremental parsing after the call returns.
    func transientHighlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights
}

extension SyntaxProviding {
    public func highlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights {
        SyntaxHighlights(spans: await highlights(for: snapshot), isLimited: false)
    }

    /// Providers that retain regular inputs must override this method to release transient inputs.
    public func transientHighlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights {
        await highlightsWithStatus(for: snapshot)
    }
}

public protocol WorkspaceReading: Sendable {
    func rootIdentity(at root: URL) async throws -> WorkspaceRootIdentity?
    func invalidateRepositoryScans(in root: URL)
    func changes(in root: URL) async throws -> FileListing
    func repositoryObservationRoots(in root: URL) async throws -> [URL]
    func repositoryObservationFiles(in root: URL) async throws -> [URL]
    func revalidateRepositoryObservationFiles(in root: URL) async throws -> [URL]
    func history(in root: URL, path: String) async throws -> [FileCommit]
    func repositoryHistory(
        in root: URL, revision: String?, offset: Int, limit: Int
    ) async throws -> RepositoryHistoryPage
    func branch(in root: URL) async throws -> String
    func validateComparison(in root: URL, path: String) async throws
    func files(in root: URL) async throws -> FileListing
    func read(_ url: URL) async throws -> TextSnapshot
    func readDeletedOrCurrent(_ url: URL) async throws -> TextSnapshot
    func read(in root: URL, path: String, allowMissing: Bool) async throws -> TextSnapshot
    func read(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot
    func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImagePreview
    func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> PDFPreview
    func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput
}

extension WorkspaceReading {
    public func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImagePreview {
        throw ImagePreviewFailure.unsupportedFormat
    }

    public func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> PDFPreview {
        throw PDFPreviewFailure.unsupportedFormat
    }

    public func repositoryHistory(
        in root: URL, revision: String?, offset: Int, limit: Int
    ) async throws -> RepositoryHistoryPage {
        RepositoryHistoryPage(revision: revision, commits: [], nextOffset: offset, hasMore: false)
    }
}

public struct ComparisonInput: Sendable {
    public let before: String
    public let after: String
    public let label: String
    public let revision: String?
    public init(before: String, after: String, label: String, revision: String? = nil) {
        self.before = before
        self.after = after
        self.label = label
        self.revision = revision
    }
}

@MainActor public protocol ObservationLease: AnyObject {
    var isActive: Bool { get }
    func retry() async
    func cancel()
}
/// File content events are only emitted when every event in a batch is a regular-file modification.
/// Unknown, structural, dropped or coalesced events require a full rescan.
public enum WorkspaceChange: Sendable {
    case fileContents([URL])
    case rescan
}
extension ObservationLease { public func retry() async {} }
@MainActor public protocol FileObserving: AnyObject {
    func observeWorkspace(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) async
        -> any ObservationLease
    func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) -> any ObservationLease
    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease
}

extension FileObserving {
    public func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        await observeWorkspace(url) { onChange(.rescan) }
    }
    public func observeWorkspace(
        _ url: URL, onChange: @escaping @MainActor @Sendable () -> Void
    ) async -> any ObservationLease {
        observe(url, onChange: onChange)
    }
}

extension WorkspaceReading {
    public func rootIdentity(at root: URL) async throws -> WorkspaceRootIdentity? { nil }
    public func read(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot {
        guard expectedRootIdentity == nil else {
            throw WorkspaceFailure.unavailable(
                DomainStrings.text("This workspace provider cannot verify folder identity."))
        }
        return try await read(in: root, path: path, allowMissing: allowMissing)
    }
    public func invalidateRepositoryScans(in root: URL) {}
    public func repositoryObservationRoots(in root: URL) async throws -> [URL] { [] }
    public func repositoryObservationFiles(in root: URL) async throws -> [URL] { [] }
    public func revalidateRepositoryObservationFiles(in root: URL) async throws -> [URL] {
        try await repositoryObservationFiles(in: root)
    }
    public func readDeletedOrCurrent(_ url: URL) async throws -> TextSnapshot { try await read(url) }
    public func read(in root: URL, path: String, allowMissing: Bool) async throws -> TextSnapshot {
        let url = root.appendingPathComponent(path)
        return try await allowMissing ? readDeletedOrCurrent(url) : read(url)
    }
    public func changes(in root: URL) async throws -> FileListing { try await files(in: root) }
    public func history(in root: URL, path: String) async throws -> [FileCommit] { [] }
    public func branch(in root: URL) async throws -> String { "HEAD" }
    public func validateComparison(in root: URL, path: String) async throws {}
}
