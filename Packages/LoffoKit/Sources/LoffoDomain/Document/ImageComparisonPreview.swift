import Foundation

public struct ImageAssetObservation: Sendable, Equatable {
    public let preview: ImagePreview
    public let byteCount: Int
    public let sha256Hex: String

    public init(preview: ImagePreview, byteCount: Int, sha256Hex: String) {
        self.preview = preview
        self.byteCount = max(0, byteCount)
        self.sha256Hex = sha256Hex
    }
}

public struct ImageComparisonPreview: Sendable, Equatable {
    public let before: ImageAssetObservation?
    public let after: ImageAssetObservation?
    public let baselineLabel: String
    public let revision: String?

    public init(
        before: ImageAssetObservation?,
        after: ImageAssetObservation?,
        baselineLabel: String,
        revision: String?
    ) {
        self.before = before
        self.after = after
        self.baselineLabel = baselineLabel
        self.revision = revision
    }

    public var isByteIdentical: Bool {
        guard let before, let after else { return false }
        return before.byteCount == after.byteCount && before.sha256Hex == after.sha256Hex
    }
}

public protocol WorkspaceImageComparing: Sendable {
    func baselineImageObservation(
        in root: URL, path: String, revision: String?
    ) async throws -> (observation: ImageAssetObservation?, label: String, revision: String)

    func workingImageObservation(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImageAssetObservation?
}
