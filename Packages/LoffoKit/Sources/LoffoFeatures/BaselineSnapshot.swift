import Foundation
import LoffoDomain
import LoffoProcessing

/// Accounts for a running comparison until its last worker releases the input.
final class BaselineLease: Sendable {
    static let reservedBytes = 8 * 1_024 * 1_024
    private let permit: WorkPermit
    init(permit: WorkPermit) { self.permit = permit }
    deinit {
        let permit = permit
        Task { await permit.release() }
    }
}

struct BaselineSnapshot: Sendable {
    let content: SnapshotText
    private let retainedLease: RetainedByteLease?
    var text: String { content.text }
    let label: String
    let revision: String?
    var estimatedBytes: Int { content.text.utf8.count + 256 }

    init(
        content: SnapshotText, label: String, revision: String?,
        retainedLease: RetainedByteLease? = nil
    ) {
        self.content = content
        self.label = label
        self.revision = revision
        self.retainedLease = retainedLease
    }

    /// Validate a provider's pinned baseline once, before publishing it to a window.
    static func capture(
        _ input: ComparisonInput, work: ProjectionWork, retainedBytes: RetainedByteLedger
    ) async throws -> Self {
        guard input.before.utf8.count <= TextLimits.bytes else { throw WorkspaceFailure.tooLarge }
        try input.baseline.validateComparisonLineEndings()
        // The Git adapter already validated every terminator when decoding the immutable blob.
        if input.baseline.validatedLineCount == nil && !input.before.isEmpty {
            try await work.run(bytes: input.before.utf8.count) {
                var terminators = 0
                for (index, character) in input.before.enumerated() {
                    if index.isMultiple(of: 4_096) { try Task.checkCancellation() }
                    if character.isNewline { terminators += 1 }
                    guard terminators < TextLimits.lines else {
                        throw WorkspaceFailure.unsupportedComparison(
                            "The baseline exceeds the 30,000-line prototype limit.")
                    }
                }
            }
        }
        let estimatedBytes = input.baseline.text.utf8.count + 256
        let retainedLease = try await retainedBytes.retain(bytes: estimatedBytes, category: .baseline)
        return Self(
            content: input.baseline, label: input.label, revision: input.revision,
            retainedLease: retainedLease)
    }
}
