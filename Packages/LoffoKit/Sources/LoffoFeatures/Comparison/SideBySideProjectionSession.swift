import Foundation
import LoffoDomain

/// Owns the bounded CPU task that turns an immutable unified Diff into a split projection.
/// WorkspaceModel remains responsible for deciding whether a completed projection is still current.
@MainActor final class SideBySideProjectionSession {
    enum Outcome {
        case success(SideBySideProjection)
        case failure(String)
    }

    private let work: ProjectionWork
    private var worker: Task<Void, Never>?
    private var generation = UUID()

    var isRunning: Bool { worker != nil }

    init(work: ProjectionWork) {
        self.work = work
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        generation = UUID()
    }

    func prepare(
        result: DiffResult,
        syntax: ComparisonSyntax,
        completion: @escaping @MainActor (Outcome) -> Void
    ) {
        cancel()
        let generation = generation
        let work = work
        worker = Task { [weak self] in
            do {
                let bytes = Self.estimatedBytes(result: result, syntax: syntax)
                let projection = try await work.run(bytes: bytes) {
                    try SideBySideProjection.cancellable(
                        result: result, beforeSyntax: syntax.before.spans,
                        afterSyntax: syntax.after.spans)
                }
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.worker = nil
                completion(.success(projection))
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.worker = nil
                completion(.failure(error.localizedDescription))
            }
        }
    }

    private static func estimatedBytes(result: DiffResult, syntax: ComparisonSyntax) -> Int {
        8 * 1_024 * 1_024 + syntax.inputBytes * 4
            + result.lines.count * 192 + syntax.estimatedSpanBytes
    }
}
