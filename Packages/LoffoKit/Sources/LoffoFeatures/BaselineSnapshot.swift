import Foundation
import LoffoDomain

/// Reserves a conservative estimated allowance before loading. Copies retain the same lease.
final class BaselineLease: Sendable {
    static let reservedBytes = 8 * 1_024 * 1_024
    private let admission: WorkAdmission
    init(admission: WorkAdmission) { self.admission = admission }
    deinit {
        let admission = admission
        Task { await admission.release(bytes: Self.reservedBytes) }
    }
}

struct BaselineSnapshot: Sendable {
    let intent: UUID
    let content: SnapshotText
    var text: String { content.text }
    let label: String
    let revision: String?
    let lease: BaselineLease

    /// Validate a provider's pinned baseline once, before publishing it to a window.
    static func capture(
        _ input: ComparisonInput, intent: UUID, lease: BaselineLease, work: ProjectionWork
    ) async throws -> Self {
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
        return Self(
            intent: intent, content: input.baseline, label: input.label, revision: input.revision,
            lease: lease)
    }
}
